// The native half of the dev loop, for the Mac and the iPhone simulator. scripts/dev.sh compiles it in the place
// of the empty mac/bloodkit_dev.m, in its own copy of the code. It wakes up only when dev.sh started the app.
//
// Everything goes through one folder, BK_DEV_DIR:
//   state.json   what the app keeps over a reload (see dev_hooks.blood.in)
//   ready        written once the first whole frame is on screen
//   error.txt    a failed build; while it is there every window shows it
//   req, res     a question of bk_dev_ctl.py and its answer (`bk inspect`, `bk a11y`, `bk act`)
//   refs.json    the short names (@e1) that those answers gave to what is on screen, for the app after a reload too
//   record.*     the last recording, until bk_dev_ctl.py takes it
//
// bk_dev_chrome.inc has the window's own controls and the mouse, bk_dev_record.inc the recordings. Both are the Mac's.
#import <TargetConditionals.h>
#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>
#else
#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#import <objc/runtime.h>
#endif
#import <errno.h>
#import <fcntl.h>
#import <signal.h>
#import <sys/stat.h>
#import <unistd.h>
#import "bloodkit_internal.h"

// The build scripts look for this in a finished app and refuse to ship one that has it.
const char bk_dev_marker[] __attribute__((used)) = "__bk_dev_build__";

// Keep the original directory open for the process lifetime, even if its path is replaced.
static int g_dir = -1;

static int dev_open_dir(const char *path) {
    // Darwin's temporary directories can start with the system aliases /tmp and /var.
    char physical[PATH_MAX];
    if (strncmp(path, "/tmp/", 5) == 0 || strncmp(path, "/var/", 5) == 0) {
        if (snprintf(physical, sizeof physical, "/private%s", path) >= (int)sizeof physical) {
            errno = ENAMETOOLONG;
            return -1;
        }
        path = physical;
    }
    // O_NOFOLLOW_ANY covers every component and Darwin rejects combining it with O_NOFOLLOW.
    return open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW_ANY);
}

static int dev_open_file(const char *name, int flags, struct stat *st) {
    if (g_dir < 0) return -1;
    int fd = openat(g_dir, name, flags | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0600);
    if (fd < 0) return -1;
    if (fstat(fd, st) == 0 && S_ISREG(st->st_mode)) return fd;
    close(fd);
    if (flags & O_EXCL) unlinkat(g_dir, name, 0);
    return -1;
}

static NSData *dev_read(int fd, off_t size) {
    if (size <= 0 || size > (16u << 20)) return nil;
    NSMutableData *data = [NSMutableData dataWithLength:(size_t)size];
    uint8_t *bytes = data.mutableBytes;
    size_t left = data.length;
    while (left) {
        ssize_t n = read(fd, bytes, left);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return nil;
        bytes += n;
        left -= n;
    }
    return data;
}

static BOOL dev_replace(const char *name, const uint8_t *bytes, size_t left) {
    char tmp[32];
    snprintf(tmp, sizeof tmp, ".bk-%08x%08x", arc4random(), arc4random());
    struct stat st;
    int fd = dev_open_file(tmp, O_WRONLY | O_CREAT | O_EXCL, &st);
    if (fd < 0) return NO;
    while (left) {
        ssize_t n = write(fd, bytes, left);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) break;
        bytes += n;
        left -= n;
    }
    if (close(fd) == 0 && !left && renameat(g_dir, tmp, g_dir, name) == 0) return YES;
    unlinkat(g_dir, tmp, 0);
    return NO;
}

// --- What the Blood side asks ---

uint32_t bk_dev_flags(void) {
    if (g_dir < 0) return 0u;
    const char *warn = getenv("BK_DEV_WARN");
    return 1u | ((warn && strcmp(warn, "0") == 0) ? 0u : 2u);
}

uint32_t bk_dev_state_read(uint8_t *out, size_t cap) {
    struct stat st;
    int fd = dev_open_file("state.json", O_RDONLY, &st);
    if (fd < 0) return 0u;
    NSData *d = dev_read(fd, st.st_size);
    close(fd);
    if (!d.length) return 0u;
    if (out && cap > 0) memcpy(out, d.bytes, MIN(cap, d.length));
    return (uint32_t)d.length;
}

void bk_dev_state_write(const uint8_t *json, size_t len) {
    dev_replace("state.json", json, len);
    static BOOL ready = NO;
    if (!ready) ready = dev_replace("ready", NULL, 0);
}

// All calls run on the UI thread. The host owns the bytes until the next
// publish for the same handle, including while a different window is busy.
typedef struct {
    uint64_t handle, sequence;
    NSData *tree, *outline, *routes, *scroll;
    NSString *act;
    NSDictionary *act_info; // what the answer says of a click
    BOOL act_shows, act_holds, busy; // `act_holds` until the mouse is done
    int act_frames;
    double act_began;
} BKDevWindow;
static BKDevWindow g_windows[32];
static uint64_t g_sequence;
static NSData *g_steps[32];
static uint64_t g_next_step;

static NSString *dev_id(BKDevWindow *w) {
    return [NSString stringWithFormat:@"w%llu", (unsigned long long)w->handle];
}

void bk_dev_log(const uint8_t *line, size_t len) {
    if (len > 8 && !memcmp(line, "BK_STEP ", 8)) {
        g_steps[g_next_step++ % 32] = [NSData dataWithBytes:line + 8 length:len - 8];
        return;
    }
    fprintf(stderr, "%.*s\n", (int)len, (const char *)line);
}

static NSData *dev_timeline(NSString *window, BOOL wasted) {
    uint64_t first = g_next_step > 32 ? g_next_step - 32 : 0;
    NSString *start = [NSString stringWithFormat:@"{\"capacity\":32,\"dropped\":%llu,\"steps\":[", (unsigned long long)first];
    NSMutableData *out = [[start dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
    BOOL comma = NO;
    for (uint64_t i = first; i < g_next_step; i++) {
        NSData *bytes = g_steps[i % 32];
        if (window || wasted) {
            NSDictionary *step = [NSJSONSerialization JSONObjectWithData:bytes options:0 error:NULL];
            if (window && ![step[@"window"] isEqual:window]) continue;
            if (wasted && ![step[@"wasted"] boolValue]) continue;
        }
        if (comma) [out appendBytes:"," length:1];
        [out appendData:bytes];
        comma = YES;
    }
    [out appendBytes:"]}" length:2];
    return out;
}

/// `res` is one line of JSON and then what was asked for, as it is.
static void dev_reply(BKDevWindow *w, NSString *rid, NSString *error, NSData *body) {
#if TARGET_OS_IPHONE
    BOOL active = UIApplication.sharedApplication.applicationState == UIApplicationStateActive;
#else
    BOOL active = NSApp.isActive || NSApp.keyWindow != nil; // must never come from `bk act`
#endif
    NSMutableDictionary *head = [@{ @"id" : rid, @"ok" : @(!error), @"active" : @(active), @"frames" : @(w ? w->act_frames : 0) } mutableCopy];
    if (w) head[@"window"] = dev_id(w);
    if (error) head[@"error"] = error;
    else if (w && w->act_info) [head addEntriesFromDictionary:w->act_info];
    NSMutableData *out = [[NSJSONSerialization dataWithJSONObject:head options:0 error:NULL] mutableCopy];
    [out appendBytes:"\n" length:1];
    if (body) [out appendData:body];
    dev_replace("res", out.bytes, out.length);
}

static void dev_answer(NSString *rid, NSString *error, NSData *body) {
    dev_reply(NULL, rid, error, body);
}

static void dev_prune(void) {
    for (unsigned i = 0; i < 32; i++) {
        BKDevWindow *w = &g_windows[i];
        if (!w->handle || bk_slot_get(w->handle)) continue;
        if (w->act) dev_reply(w, w->act, @"window closed before the next frame", nil);
        *w = (BKDevWindow){0};
    }
}

static BKDevWindow *dev_window(uint64_t handle, BOOL create) {
    BKDevWindow *empty = NULL;
    if (!handle) return NULL;
    for (unsigned i = 0; i < 32; i++) {
        BKDevWindow *w = &g_windows[i];
        if (w->handle == handle) return w;
        if (!w->handle && !empty) empty = w;
    }
    if (!create || !empty) return NULL;
    empty->handle = handle;
    empty->sequence = ++g_sequence;
    return empty;
}

static NSData *dev_outline(BKDevWindow *w);

void bk_dev_publish(uint64_t handle, uint32_t busy, const uint8_t *tree, size_t tree_len, const uint8_t *outline, size_t outline_len,
                    const uint8_t *routes, size_t routes_len) {
    BKDevWindow *w = dev_window(handle, NO);
    if (!w) {
        dev_prune();
        w = dev_window(handle, YES);
        if (!w) return;
    }
    w->busy = busy != 0;
    if (tree_len) { // else it is as before
        w->tree = [NSData dataWithBytes:tree length:tree_len];
        w->outline = [NSData dataWithBytes:outline length:outline_len];
        w->routes = [NSData dataWithBytes:routes length:routes_len];
    }
    // An app that never rests must not keep the answer for ever.
    if (!w->act || w->act_holds || (++w->act_frames < 10 && busy)) return;
    dev_reply(w, w->act, nil, w->act_shows ? dev_outline(w) : nil);
    w->act = nil;
    w->act_info = nil;
}

uint32_t bk_dev_scroll_take(uint8_t *out, size_t cap) {
    uint64_t handle;
    if (cap < sizeof handle) return 0;
    memcpy(&handle, out, sizeof handle);
    BKDevWindow *w = dev_window(handle, NO);
    if (!w) return 0;
    NSData *d = w->scroll;
    w->scroll = nil;
    if (!d || d.length > cap) return 0u;
    memcpy(out, d.bytes, d.length);
    return (uint32_t)d.length;
}

static NSString *dev_text(NSDictionary *from, NSString *key) {
    NSString *s = from[key];
    return [s isKindOfClass:NSString.class] ? s : @"";
}

// --- What is on screen ---

/// One control or text: a node of the tree, and how input gets to it.
@interface BKDevNode : NSObject
@property (nonatomic, strong) NSMutableDictionary *json; // as `bk inspect` shows it
@property (nonatomic, copy) NSString *group, *key;       // `key` stays the same as long as the control does
@property (nonatomic, strong) NSDictionary *route;       // the event that stands for a tap or for typing, if any
#if !TARGET_OS_IPHONE
@property (nonatomic, strong) NSView *view;              // where a press has to land
@property (nonatomic, strong) id item;                   // in the sidebar's list
@property (nonatomic, assign) BOOL drawn;                // by a frame, and not a view of its own
@property (nonatomic, copy) NSRect (^where)(void);       // what shows of it now, in the window's coordinates
#endif
@end
@implementation BKDevNode
@end

// Short names, given when someone first asks. They are kept in the folder: after a reload @e4 must not be another control.
static NSMutableDictionary<NSString *, NSNumber *> *g_refs;
static BOOL g_refs_new;

static void dev_load_refs(void) {
    struct stat st;
    int fd = dev_open_file("refs.json", O_RDONLY, &st);
    NSData *d = fd >= 0 ? dev_read(fd, st.st_size) : nil;
    if (fd >= 0) close(fd);
    id old = d ? [NSJSONSerialization JSONObjectWithData:d options:NSJSONReadingMutableContainers error:NULL] : nil;
    g_refs = [old isKindOfClass:NSMutableDictionary.class] ? old : [NSMutableDictionary dictionary];
}

static NSString *dev_ref(BKDevWindow *w, NSString *key) {
    if (!g_refs) dev_load_refs();
    key = [NSString stringWithFormat:@"%@/%@", dev_id(w), key];
    NSNumber *n = g_refs[key];
    if (![n isKindOfClass:NSNumber.class]) {
        g_refs[key] = n = @(g_refs.count + 1);
        g_refs_new = YES;
    }
    return [NSString stringWithFormat:@"@e%@", n];
}

static void dev_save_refs(void) {
    if (!g_refs_new) return;
    g_refs_new = NO;
    NSData *d = [NSJSONSerialization dataWithJSONObject:g_refs options:0 error:NULL];
    dev_replace("refs.json", d.bytes, d.length);
}

#if !TARGET_OS_IPHONE
/// "button "Save" (@e4)"
static NSString *dev_say(BKDevNode *n) {
    NSString *label = dev_text(n.json, @"label"), *nid = dev_text(n.json, @"id");
    return [NSString stringWithFormat:@"%@ \"%@\" (%@)", dev_text(n.json, @"role"), label.length ? label : nid, dev_text(n.json, @"ref")];
}

#include "bk_dev_chrome.inc"
#endif

/// All that is on screen, in order. `tree` becomes what `bk inspect` shows, or stays nil when nothing was added to `w->tree`.
static NSArray<BKDevNode *> *dev_nodes(BKDevWindow *w, NSMutableDictionary **tree) {
    NSMutableDictionary *all = w->tree ? [NSJSONSerialization JSONObjectWithData:w->tree options:NSJSONReadingMutableContainers error:NULL] : nil;
    NSArray<NSDictionary *> *routes = w->routes ? [NSJSONSerialization JSONObjectWithData:w->routes options:0 error:NULL] : nil;
    NSMutableDictionary<NSString *, NSDictionary *> *route = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSNumber *, NSString *> *names = [NSMutableDictionary dictionary];
    for (NSDictionary *r in routes) {
        if ([r[@"verb"] isEqual:@"name"]) names[r[@"a"]] = r[@"id"]; else route[dev_text(r, @"ref")] = r;
    }
    NSMutableArray<BKDevNode *> *nodes = [NSMutableArray array];
    BOOL grouped = [all[@"groups"] isKindOfClass:NSArray.class];
    for (NSDictionary *g in grouped ? all[@"groups"] : nil) {
        for (NSMutableDictionary *json in g[@"nodes"]) {
            BKDevNode *n = [BKDevNode new];
            n.json = json;
            n.group = dev_text(g, @"name");
            n.key = dev_text(json, @"ref");
            n.route = route[n.key];
            [nodes addObject:n];
            [route removeObjectForKey:n.key];
        }
    }
    // Every route has its node. A tree without groups is a test's
    for (NSDictionary *r in grouped ? nil : routes) {
        NSString *key = dev_text(r, @"ref").length ? r[@"ref"] : dev_text(r, @"id");
        BKDevNode *n = [BKDevNode new];
        n.json = [@{ @"ref" : key, @"id" : dev_text(r, @"id"), @"role" : @"control", @"label" : @"", @"enabled" : r[@"enabled"] } mutableCopy];
        n.key = key;
        n.route = r;
        [nodes addObject:n];
    }
#if !TARGET_OS_IPHONE
    BkWindowSlot *slot = bk_slot_get(w->handle);
    if (grouped && slot) dev_add_native(slot, all, names, nodes);
#endif
    for (BKDevNode *n in nodes) if (n.key.length) n.json[@"ref"] = dev_ref(w, n.key);
    dev_save_refs();
    if (!grouped || !tree) return nodes;
    NSMutableArray *groups = [NSMutableArray array];
    for (BKDevNode *n in nodes) {
        NSMutableDictionary *g = nil;
        for (NSMutableDictionary *o in groups) if ([o[@"name"] isEqual:n.group]) g = o;
        if (!g) [groups addObject:g = [@{ @"name" : n.group, @"nodes" : [NSMutableArray array] } mutableCopy]];
        [g[@"nodes"] addObject:n.json];
    }
    all[@"groups"] = groups;
    *tree = all;
    return nodes;
}

static NSData *dev_tree(BKDevWindow *w) {
    NSMutableDictionary *tree = nil;
    dev_nodes(w, &tree);
    return tree ? [NSJSONSerialization dataWithJSONObject:tree options:0 error:NULL] : w->tree;
}

/// One line of the outline, as dev_outline in dev_hooks.blood.in writes it.
static NSString *dev_line(BKDevNode *n) {
    NSMutableString *out = [NSMutableString stringWithFormat:@"    - %@", dev_text(n.json, @"role")];
    NSString *(^quoted)(NSString *) = ^(NSString *s) {
        NSData *d = [NSJSONSerialization dataWithJSONObject:s options:NSJSONWritingFragmentsAllowed | NSJSONWritingWithoutEscapingSlashes error:NULL];
        return [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
    };
    if (dev_text(n.json, @"label").length) [out appendFormat:@" %@", quoted(n.json[@"label"])];
    if ([n.json[@"pinned"] boolValue]) [out appendString:@" [pinned]"];
    if (n.json[@"expanded"]) [out appendString:[n.json[@"expanded"] boolValue] ? @" [expanded]" : @" [collapsed]"];
    if ([n.json[@"selected"] boolValue]) [out appendString:@" [selected]"];
    if (![n.json[@"enabled"] boolValue]) [out appendString:@" [disabled]"];
    [out appendFormat:@" [ref=%@]", dev_text(n.json, @"ref")];
    if (dev_text(n.json, @"value").length) [out appendFormat:@": %@", quoted(n.json[@"value"])];
    return out;
}

/// The frame's own outline with the short refs, and the window's own controls before the page.
static NSData *dev_outline(BKDevWindow *w) {
    NSString *drawn = w->outline ? [[NSString alloc] initWithData:w->outline encoding:NSUTF8StringEncoding] : nil;
    NSArray<BKDevNode *> *nodes = dev_nodes(w, NULL);
    if (!drawn.length || !nodes.count) return w->outline;
    NSMutableDictionary<NSString *, NSString *> *ref = [NSMutableDictionary dictionary];
    NSMutableArray<NSString *> *lines = [NSMutableArray array], *bar = [NSMutableArray array], *side = [NSMutableArray array];
    for (BKDevNode *n in nodes) {
        if (n.route) ref[[NSString stringWithFormat:@"[ref=%@]", n.key]] = [NSString stringWithFormat:@"[ref=%@]", dev_text(n.json, @"ref")];
        if ([n.group isEqual:@"sidebar"]) [side addObject:dev_line(n)];
        else if ([n.group isEqual:@"toolbar"]) [bar addObject:dev_line(n)];
    }
#if TARGET_OS_IPHONE
    [bar removeAllObjects];
#endif
    BOOL skips = NO;
    for (NSString *line in [drawn componentsSeparatedByString:@"\n"]) {
        BOOL heading = [line hasPrefix:@"  - "];
        if (heading) skips = bar.count && [line isEqual:@"  - toolbar:"]; // it comes with what the window added
        if (skips) continue;
        // The state is after the label, and a label may say anything: only the last one on the line is the ref
        NSRange at = [line rangeOfString:@" [ref=n" options:NSBackwardsSearch];
        NSRange end = at.location == NSNotFound ? at : [line rangeOfString:@"]" options:0 range:NSMakeRange(at.location, line.length - at.location)];
        NSString *new = end.location == NSNotFound ? nil : ref[[line substringWithRange:NSMakeRange(at.location + 1, end.location - at.location)]];
        [lines addObject:new ? [line stringByReplacingCharactersInRange:NSMakeRange(at.location + 1, end.location - at.location) withString:new] : line];
        if (lines.count != 1) continue; // the window's own line
        if (side.count) [lines addObjectsFromArray:[@[ @"  - sidebar:" ] arrayByAddingObjectsFromArray:side]];
        if (bar.count) [lines addObjectsFromArray:[@[ @"  - toolbar:" ] arrayByAddingObjectsFromArray:bar]];
    }
    return [[lines componentsJoinedByString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding];
}

/// Whether `bk act` can do `verb` to it.
static BOOL dev_takes(BKDevNode *n, NSString *verb) {
#if !TARGET_OS_IPHONE
    if ([verb isEqual:@"click"] || [verb isEqual:@"drag"]) return n.where != nil;
    if ([verb isEqual:@"tap"] && !n.route) return n.where != nil; // the window's own: a tap on it is a click
#endif
    return [n.route[@"verb"] isEqual:verb];
}

/// Finds what `target` names: a ref, or else an id, or else a label that only one control has. Returns what is wrong, or nil.
static NSString *dev_find(NSArray<BKDevNode *> *nodes, NSString *target, NSString *verb, BKDevNode **found) {
    NSMutableArray<BKDevNode *> *hits = [NSMutableArray array];
    BKDevNode *other = nil;
    NSString *by = @"id";
    for (BKDevNode *n in nodes) {
        if (!n.key.length || !([n.json[@"ref"] isEqual:target] || (n.route && [n.key isEqual:target]))) continue;
        [hits addObject:n]; // no two have the same
        break;
    }
    for (BKDevNode *n in hits.count ? nil : nodes) {
        if (!n.key.length || !target.length || ![n.json[@"id"] isEqual:target]) continue;
        if (dev_takes(n, verb)) [hits addObject:n]; else other = other ?: n;
    }
    if (!hits.count && other) [hits addObject:other];
    // Every control that can be used and is called so counts, also one that takes other input: a guess would be worse than a question
    for (int loose = 0; loose < 2 && !hits.count && target.length; loose++) {
        by = @"label";
        NSMutableArray<BKDevNode *> *choices = [NSMutableArray array]; // of a menu that is closed: what is in sight goes first
        for (BKDevNode *n in nodes) {
            NSString *label = dev_text(n.json, @"label");
            if (!n.key.length || !label.length) continue;
            if (loose ? [label caseInsensitiveCompare:target] != NSOrderedSame : ![label isEqual:target]) continue;
            if (![n.json[@"enabled"] boolValue]) other = other ?: n;
            else [[n.json[@"role"] isEqual:@"menuitem"] ? choices : hits addObject:n];
        }
        if (!hits.count) [hits addObjectsFromArray:choices];
    }
    if (!hits.count && other) [hits addObject:other];
    if (hits.count > 1) {
        NSMutableArray *names = [NSMutableArray array];
        for (BKDevNode *n in hits) {
            [names addObject:[NSString stringWithFormat:@"%@ %@ id=\"%@\" in %@", dev_text(n.json, @"ref"), dev_text(n.json, @"role"), dev_text(n.json, @"id"), n.group ?: @"the window"]];
        }
        return [NSString stringWithFormat:@"\"%@\" is the %@ of several controls. Use a ref: %@", target, by, [names componentsJoinedByString:@"; "]];
    }
    BKDevNode *hit = hits.firstObject;
    if (!hit) return [NSString stringWithFormat:@"nothing on screen that takes input has the ref, id or label \"%@\". See bk a11y", target];
    if (!dev_takes(hit, verb)) {
        BOOL menu = [verb isEqual:@"tap"] && [hit.group isEqual:@"toolbar"] && [hit.json[@"role"] isEqual:@"combobox"];
        return [NSString stringWithFormat:@"\"%@\" doesn't take %@%@", target, verb, menu ? @": it opens a menu. Tap one of its choices, which bk a11y lists after it" : @""];
    }
    if (![hit.json[@"enabled"] boolValue]) return [NSString stringWithFormat:@"\"%@\" is disabled", target];
    *found = hit;
    return nil;
}

#if !TARGET_OS_IPHONE
static NSDictionary *dev_brief(BKDevNode *n) {
    return @{ @"ref" : dev_text(n.json, @"ref"), @"id" : dev_text(n.json, @"id"), @"role" : dev_text(n.json, @"role"), @"label" : dev_text(n.json, @"label") };
}

/// The answer of a click or a drag comes with the next frame, or now if it failed.
static void dev_act_done(uint64_t handle, NSString *rid, NSString *error, NSDictionary *info) {
    BKDevWindow *w = dev_window(handle, NO);
    if (!w || ![w->act isEqual:rid]) return;
    w->act_holds = NO;
    w->act_frames = 0;
    w->act_info = info;
    if (error) {
        dev_reply(w, rid, error, nil);
        w->act = nil;
        w->act_info = nil;
        return;
    }
    bk_app_wake_window(handle);
}

/// Moves and presses the mouse. It runs out of the main queue's own turn, for AppKit may follow the mouse in a loop in here.
static void dev_act_mouse(uint64_t handle, NSString *rid, BKDevNode *n, BKDevNode *to, NSDictionary *req) {
    CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, ^{ @autoreleasepool {
        if (to) {
            NSString *error = dev_drag(n, to, dev_text(req, @"at"), ^(NSString *failed, NSString *over) {
                dev_act_done(handle, rid, failed, @{ @"target" : dev_brief(n), @"to" : dev_brief(to), @"hit" : over ?: @"" });
            });
            if (error) dev_act_done(handle, rid, error, nil);
            return;
        }
        NSPoint p = NSZeroPoint;
        NSString *error = dev_aim(n, 0.5, &p);
        NSWindow *win = n.view.window;
        NSView *hit = error ? nil : dev_hit(win, p);
        if (!error) error = dev_missed(n, p, hit);
        if (error) return dev_act_done(handle, rid, error, nil);
        NSArray *at = dev_frame((NSView *)bk_slot_get(handle)->canvas, NSMakeRect(p.x, p.y, 0.5, 0.5));
        dev_click(win, p, [req[@"right"] isEqual:@YES], [req[@"double"] isEqual:@YES]);
        NSMutableDictionary *info = [@{ @"target" : dev_brief(n), @"hit" : NSStringFromClass(hit.class), @"at" : at.count ? @[ at[0], at[1] ] : @[] } mutableCopy];
        if (g_menu.count) info[@"menu"] = [g_menu copy];
        g_menu = nil;
        dev_act_done(handle, rid, nil, info);
    } });
    CFRunLoopWakeUp(CFRunLoopGetMain());
}

#include "bk_dev_record.inc"
#endif

/// Puts the input among the events of the window, where VoiceOver's and the keyboard's go too. Nothing becomes active or key.
static NSString *dev_act(BKDevWindow *w, NSString *rid, NSDictionary *req) {
    if (w->act && CACurrentMediaTime() - w->act_began < (w->act_holds ? 10.0 : 2.0)) return @"the app still works on another bk act";
    BkWindowSlot *slot = bk_slot_get(w->handle);
    if (!slot) return @"the app has no window";
    NSString *verb = dev_text(req, @"verb"), *target = dev_text(req, @"target");
    BOOL drags = [verb isEqual:@"drag"], mouse = drags || [verb isEqual:@"click"];
#if TARGET_OS_IPHONE
    if (mouse) return @"click and drag are the Mac's mouse. Use tap";
#endif
    BKDevNode *n = nil, *to = nil;
    BkEvent ev = {0};
    if ([verb isEqual:@"scroll"]) {
        NSArray *lists = [[NSJSONSerialization JSONObjectWithData:w->tree options:0 error:NULL] valueForKeyPath:@"lists.id"];
        if (![lists containsObject:target]) return [NSString stringWithFormat:@"no list on screen has the id \"%@\"", target];
        NSNumber *row = req[@"row"], *by = req[@"by"];
        if (![row isKindOfClass:NSNumber.class] || ![by isKindOfClass:NSNumber.class]) return @"scroll needs a row or a distance";
        w->scroll = [NSJSONSerialization dataWithJSONObject:@{ @"id" : target, @"row" : @(row.longLongValue), @"by" : by } options:0 error:NULL];
    } else {
        NSArray<BKDevNode *> *nodes = dev_nodes(w, NULL);
        NSString *error = dev_find(nodes, target, verb, &n);
        if (!error && drags) error = dev_find(nodes, dev_text(req, @"to"), verb, &to);
        if (error) return error;
        mouse = mouse || !n.route;
        NSDictionary *r = n.route;
        ev.kind = [r[@"kind"] unsignedIntValue];
        ev.a = [r[@"a"] unsignedIntValue];
        ev.b = [r[@"b"] unsignedIntValue];
        ev.c = [r[@"c"] unsignedIntValue];
        ev.d = [r[@"d"] unsignedIntValue];
        ev.x = (float)ev.c;
        ev.timestamp_s = CACurrentMediaTime();
        if ([verb isEqual:@"type"]) {
            NSData *text = [dev_text(req, @"text") dataUsingEncoding:NSUTF8StringEncoding];
            if (text.length) {
                ev.text_off = bk_slot_push_native_text(slot, text.bytes, text.length, &ev.text_len);
                if (!ev.text_off) return @"the text is too long";
            }
            if ([req[@"submit"] isEqual:@YES]) {
                ev.kind = ev.kind == BK_EV_NATIVE_TEXT_CHANGED ? BK_EV_NATIVE_TEXT_SUBMITTED : BK_EV_HOSTED_SEARCH_SUBMITTED;
            }
        }
    }
    w->act = rid;
    w->act_info = nil;
    w->act_shows = [req[@"show"] isEqual:@YES];
    w->act_holds = mouse;
    w->act_frames = 0;
    w->act_began = CACurrentMediaTime();
#if !TARGET_OS_IPHONE
    dev_record_mark(n ? [NSString stringWithFormat:@"%@ %@", verb, dev_text(n.json, @"label").length ? dev_text(n.json, @"label") : target] : verb);
    if (mouse) {
        dev_act_mouse(w->handle, rid, n, to, req);
        return nil;
    }
#endif
    if (n) bk_slot_push_event(slot, ev);
    bk_app_wake_window(w->handle);
    return nil;
}

/// The loop is about to end the app. The answer comes after the next frame, which writes down what was typed last.
static NSString *dev_flush(NSString *rid) {
    BKDevWindow *first = NULL; // the one whose state is kept
    for (unsigned i = 0; i < 32; i++) {
        BKDevWindow *w = &g_windows[i];
        BkWindowSlot *slot = w->tree ? bk_slot_get(w->handle) : NULL;
        if (!slot || slot->style_mode == BK_WIN_HEADLESS || slot->style_mode == BK_WIN_SETTINGS) continue;
        if (!first || w->sequence < first->sequence) first = w;
    }
    if (!first) return @"the app has drawn nothing yet";
    if (first->act) return @"the app still works on a bk act";
    first->act = rid;
    first->act_info = nil;
    first->act_shows = first->act_holds = NO;
    first->act_frames = 0;
    first->act_began = CACurrentMediaTime();
    bk_app_wake_window(first->handle);
    return nil;
}

/// Runs when anything in the folder changed, also for the files written here.
static void dev_request(void) {
    struct stat st;
    int fd = dev_open_file("req", O_RDONLY, &st);
    if (fd < 0) return;
    NSData *data = dev_read(fd, st.st_size);
    close(fd);
    unlinkat(g_dir, "req", 0);
    NSDictionary *req = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
    if (![req isKindOfClass:NSDictionary.class]) return;
    NSString *rid = dev_text(req, @"id"), *op = dev_text(req, @"op"), *error = nil;
    dev_prune();
    // The file protocol accepts both JSON fields and /op?window=... paths.
    NSURLComponents *url = [NSURLComponents componentsWithString:op];
    NSMutableDictionary *args = [req mutableCopy];
    for (NSURLQueryItem *item in url.queryItems) if (item.value) args[item.name] = item.value;
    op = [url.path hasPrefix:@"/"] ? [url.path substringFromIndex:1] : url.path;
    NSString *selector = dev_text(args, @"window");
    BOOL all = [selector isEqual:@"all"];
    BOOL listing = [op isEqual:@"windows"];
    BOOL timeline = [op isEqual:@"timeline"];
    BOOL inspect = [op isEqual:@"inspect"], outline = [op isEqual:@"a11y"];
    if (all && [op isEqual:@"act"]) return dev_answer(rid, @"act requires one window", nil);
    NSMutableArray *entries = [NSMutableArray array];
    BKDevWindow *chosen = NULL;
    int best = -1;
    for (unsigned i = 0; i < 32; i++) {
        BKDevWindow *w = &g_windows[i];
        if (!w->tree) continue;
        BkWindowSlot *slot = bk_slot_get(w->handle);
        if (!slot || slot->style_mode == BK_WIN_HEADLESS) continue;
        BOOL settings = slot->style_mode == BK_WIN_SETTINGS;
        BOOL panel = slot->style_mode == BK_WIN_FLOATING_PANEL || slot->style_mode == BK_WIN_OVERLAY_HUD;
        BOOL key = slot->window.isKeyWindow;
#if TARGET_OS_IPHONE
        BOOL main = key;
#else
        BOOL main = slot->window.isMainWindow;
#endif
        NSDictionary *tree = [NSJSONSerialization JSONObjectWithData:w->tree options:0 error:NULL];
        BOOL sheet = dev_text(tree, @"sheet").length > 0;
        if (listing || all) {
            NSMutableDictionary *info = [@{@"id":dev_id(w), @"key":@(key), @"main":@(main), @"busy":@(w->busy),
                @"kind":settings ? @"settings" : panel ? @"panel" : @"document",
                @"page":dev_text(tree, @"page"), @"sheet":dev_text(tree, @"sheet")} mutableCopy];
            if (inspect && tree) info[@"tree"] = [NSJSONSerialization JSONObjectWithData:dev_tree(w) options:0 error:NULL];
            if (outline) info[@"outline"] = [[NSString alloc] initWithData:dev_outline(w) encoding:NSUTF8StringEncoding] ?: @"";
            [entries addObject:info];
            continue;
        }
        if (selector.length && ![selector isEqual:dev_id(w)] &&
            !([selector isEqual:@"main"] && !settings && !panel) &&
            !([selector isEqual:@"settings"] && settings) && !([selector isEqual:@"sheet"] && sheet)) continue;
        int score = key ? 4 : main ? 3 : (!settings && !panel) ? 2 : 1;
        if (score > best || (score == best && w->sequence < chosen->sequence)) { chosen = w; best = score; }
    }
    if (listing || (all && (inspect || outline)))
        return dev_answer(rid, nil, [NSJSONSerialization dataWithJSONObject:@{@"windows":entries} options:0 error:NULL]);
    if (timeline && (chosen || all || !selector.length))
        return dev_answer(rid, nil, dev_timeline(chosen ? dev_id(chosen) : nil, [args[@"wasted"] boolValue]));
    if ([op isEqual:@"flush"]) {
        error = dev_flush(rid);
        if (error) dev_answer(rid, error, nil);
        return;
    }
    if ([op isEqual:@"record"]) {
#if TARGET_OS_IPHONE
        return dev_answer(rid, @"record is for the Mac's windows. For a simulator use xcrun simctl io booted recordVideo", nil);
#else
        return dev_record_request(rid, req, chosen ? bk_slot_get(chosen->handle)->window : nil);
#endif
    }
    if (!chosen) error = selector.length ? @"no such window" : @"the app has drawn nothing yet";
    else if (inspect) return dev_reply(chosen, rid, nil, dev_tree(chosen));
    else if (outline) return dev_reply(chosen, rid, nil, dev_outline(chosen));
    else if ([op isEqual:@"act"]) error = dev_act(chosen, rid, req);
    else error = @"this app doesn't know that request. Restart bk dev";
    if (error) dev_reply(chosen, rid, error, nil);
}

// --- The build error on top of the windows ---

#if TARGET_OS_IPHONE
typedef UIView BKDevView;
typedef UIWindow BKDevNativeWindow;
#define DEV_COLOR(r, g, b, a) [UIColor colorWithRed:(r) green:(g) blue:(b) alpha:(a)]
#define DEV_FONT UIFont
#else
typedef NSView BKDevView;
typedef NSWindow BKDevNativeWindow;
#define DEV_COLOR(r, g, b, a) [NSColor colorWithSRGBRed:(r) green:(g) blue:(b) alpha:(a)]
#define DEV_FONT NSFont
#endif

static NSString *g_error = @"";
static BOOL g_dismissed = NO;
static void dev_show_error(void);

static NSAttributedString *dev_error_text(void) {
    NSMutableAttributedString *out = [[NSMutableAttributedString alloc] init];
    NSArray<NSString *> *lines = [g_error componentsSeparatedByString:@"\n"];
    [lines enumerateObjectsUsingBlock:^(NSString *line, NSUInteger i, BOOL *stop) {
        (void)stop;
        id color = i == 0 ? DEV_COLOR(1.0, 0.74, 0.46, 1.0) : (i == 1 ? DEV_COLOR(1.0, 0.48, 0.46, 1.0) : DEV_COLOR(0.93, 0.94, 0.97, 0.95));
        id font = [DEV_FONT monospacedSystemFontOfSize:12.0 weight:i <= 1 ? 0.3 : 0.0];
        NSString *piece = i + 1 < lines.count ? [line stringByAppendingString:@"\n"] : line;
        [out appendAttributedString:[[NSAttributedString alloc] initWithString:piece attributes:@{
            NSFontAttributeName : font, NSForegroundColorAttributeName : color }]];
    }];
    return out;
}

static void dev_style_box(CALayer *layer, CGColorRef fill, CGColorRef line, CGFloat radius, CGFloat width) {
    layer.backgroundColor = fill;
    layer.borderColor = line;
    layer.cornerRadius = radius;
    layer.borderWidth = width;
}

@interface BKDevErrorView : BKDevView
@property (nonatomic, copy) NSString *shown;
@end

@implementation BKDevErrorView {
    BKDevView *_card;
#if TARGET_OS_IPHONE
    UILabel *_title, *_hint;
    UIButton *_dismiss;
    UITextView *_text;
#else
    NSTextField *_title, *_hint;
    NSButton *_dismiss;
    NSScrollView *_scroll;
    NSTextView *_text;
#endif
}

- (void)dismiss {
    g_dismissed = YES;
    dev_show_error();
}

#if TARGET_OS_IPHONE

- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    self.layer.zPosition = 100000.0;
    _card = [[UIView alloc] initWithFrame:CGRectZero];
    _title = [[UILabel alloc] initWithFrame:CGRectZero];
    _title.text = @"BUILD ERROR";
    _hint = [[UILabel alloc] initWithFrame:CGRectZero];
    _hint.text = @"Fix it and save. The app below still works.";
    _dismiss = [UIButton buttonWithType:UIButtonTypeSystem];
    [_dismiss setTitle:@"Dismiss" forState:UIControlStateNormal];
    [_dismiss setTitleColor:DEV_COLOR(0.95, 0.95, 0.95, 1.0) forState:UIControlStateNormal];
    _dismiss.titleLabel.font = [UIFont systemFontOfSize:13.0 weight:UIFontWeightSemibold];
    _dismiss.backgroundColor = DEV_COLOR(1.0, 1.0, 1.0, 0.12);
    _dismiss.layer.cornerRadius = 7.0;
    _dismiss.accessibilityLabel = @"Dismiss Build Error";
    [_dismiss addTarget:self action:@selector(dismiss) forControlEvents:UIControlEventTouchUpInside];
    _text = [[UITextView alloc] initWithFrame:CGRectZero];
    _text.editable = NO;
    _text.textContainerInset = UIEdgeInsetsMake(10.0, 8.0, 10.0, 8.0);
    dev_style_box(_text.layer, DEV_COLOR(0.06, 0.05, 0.06, 0.94).CGColor, DEV_COLOR(1.0, 1.0, 1.0, 0.09).CGColor, 9.0, 1.0);
    [self addSubview:_card];
    for (UIView *v in @[ _title, _dismiss, _text, _hint ]) [_card addSubview:v];
    [self styleCard];
    return self;
}

- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    (void)event;
    return CGRectContainsPoint(_card.frame, point); // the app below still gets every other touch
}

- (void)layoutSubviews {
    [super layoutSubviews];
    UIEdgeInsets sa = self.safeAreaInsets;
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height;
    CGFloat top = MAX(54.0, sa.top + 8.0);
    CGFloat cw = MIN(680.0, MAX(260.0, w - 2.0 * MAX(14.0, MAX(sa.left, sa.right) + 8.0)));
    CGFloat ch = MIN(360.0, MAX(180.0, h - top - sa.bottom - 24.0));
    _card.frame = CGRectMake(floor((w - cw) * 0.5), top, cw, ch);
    _title.frame = CGRectMake(14.0, 12.0, 120.0, 24.0);
    _dismiss.frame = CGRectMake(cw - 90.0, 11.0, 76.0, 26.0);
    _text.frame = CGRectMake(14.0, 44.0, cw - 28.0, ch - 80.0);
    _hint.frame = CGRectMake(14.0, ch - 26.0, cw - 28.0, 18.0);
}

#else

- (BOOL)isFlipped { return YES; }

- (instancetype)initWithFrame:(NSRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    self.wantsLayer = YES;
    self.layer.zPosition = 100000.0;
    _card = [[NSView alloc] initWithFrame:NSZeroRect];
    _card.wantsLayer = YES;
    _card.appearance = [NSAppearance appearanceNamed:NSAppearanceNameDarkAqua];
    _title = [NSTextField labelWithString:@"BUILD ERROR"];
    _hint = [NSTextField labelWithString:@"Fix it and save. The app below still works."];
    _dismiss = [NSButton buttonWithTitle:@"Dismiss" target:self action:@selector(dismiss)];
    _dismiss.controlSize = NSControlSizeSmall;
    _dismiss.accessibilityLabel = @"Dismiss Build Error";
    _scroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    _scroll.hasVerticalScroller = YES;
    _scroll.drawsBackground = NO;
    _scroll.wantsLayer = YES;
    dev_style_box(_scroll.layer, DEV_COLOR(0.06, 0.05, 0.06, 0.94).CGColor, DEV_COLOR(1.0, 1.0, 1.0, 0.09).CGColor, 9.0, 1.0);
    _text = [[NSTextView alloc] initWithFrame:NSMakeRect(0.0, 0.0, 600.0, 300.0)];
    _text.editable = NO;
    _text.drawsBackground = NO;
    _text.textContainerInset = NSMakeSize(10.0, 10.0);
    _text.verticallyResizable = YES;
    _text.autoresizingMask = NSViewWidthSizable;
    _text.textContainer.widthTracksTextView = YES;
    _scroll.documentView = _text;
    [self addSubview:_card];
    for (NSView *v in @[ _title, _dismiss, _scroll, _hint ]) [_card addSubview:v];
    [self styleCard];
    return self;
}

- (NSView *)hitTest:(NSPoint)point {
    NSPoint p = [self convertPoint:point fromView:self.superview];
    return NSPointInRect(p, _card.frame) ? [super hitTest:point] : nil; // the app below still gets every other click
}

- (void)layout {
    [super layout];
    CGFloat w = self.bounds.size.width, h = self.bounds.size.height;
    CGFloat cw = MIN(760.0, MAX(300.0, w - 72.0));
    // A sheet can be lower than the card would like to be. All of it has to show, Dismiss and the hint too.
    CGFloat ch = MIN(420.0, MAX(MIN(180.0, h - 16.0), h - 80.0));
    _card.frame = NSMakeRect(floor((w - cw) * 0.5), MIN(44.0, floor((h - ch) * 0.5)), cw, ch);
    // The card counts from its bottom edge.
    _title.frame = NSMakeRect(16.0, ch - 35.0, 120.0, 18.0);
    _dismiss.frame = NSMakeRect(cw - 92.0, ch - 38.0, 76.0, 26.0);
    _scroll.frame = NSMakeRect(16.0, 36.0, cw - 32.0, ch - 84.0);
    _text.frame = NSMakeRect(0.0, 0.0, _scroll.contentSize.width, MAX(_text.frame.size.height, _scroll.contentSize.height));
    _hint.frame = NSMakeRect(16.0, 10.0, cw - 32.0, 18.0);
}

#endif

- (void)styleCard {
    dev_style_box(_card.layer, DEV_COLOR(0.11, 0.09, 0.10, 0.97).CGColor, DEV_COLOR(0.95, 0.26, 0.24, 1.0).CGColor, 14.0, 1.5);
    _title.font = [DEV_FONT monospacedSystemFontOfSize:12.0 weight:0.4];
    _title.textColor = DEV_COLOR(1.0, 0.42, 0.40, 1.0);
    _hint.font = [DEV_FONT systemFontOfSize:11.5 weight:0.23];
    _hint.textColor = DEV_COLOR(0.84, 0.84, 0.84, 0.9);
}

- (void)showError {
    if ([_shown isEqualToString:g_error]) return;
    _shown = g_error;
#if TARGET_OS_IPHONE
    _text.attributedText = dev_error_text();
    [self setNeedsLayout];
#else
    [_text.textStorage setAttributedString:dev_error_text()];
    self.needsLayout = YES;
#endif
}
@end

static NSArray<BKDevNativeWindow *> *dev_windows(void) {
    NSMutableArray<BKDevNativeWindow *> *out = [NSMutableArray array];
#if TARGET_OS_IPHONE
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        UIWindowScene *ws = (UIWindowScene *)scene;
        UIWindow *win = ws.keyWindow ?: ws.windows.firstObject;
        if (win) [out addObject:win];
    }
#else
    if (!NSApp) return out;
    for (NSWindow *win in NSApp.windows) {
        if (win.isVisible && win.contentView && (win.styleMask & NSWindowStyleMaskTitled) && ![win isKindOfClass:NSPanel.class]) [out addObject:win];
    }
#endif
    return out;
}

static BKDevView *dev_root(BKDevNativeWindow *win) {
#if TARGET_OS_IPHONE
    return win;
#else
    return win.contentView;
#endif
}

/// Puts the error on every window or takes it off. Called on each tick, so new windows and views put in front get it too.
static void dev_show_error(void) {
    BOOL want = g_error.length > 0 && !g_dismissed;
    for (BKDevNativeWindow *win in dev_windows()) {
        BKDevView *root = dev_root(win);
        BKDevErrorView *view = nil;
        for (BKDevView *v in root.subviews) if ([v isKindOfClass:BKDevErrorView.class]) view = (BKDevErrorView *)v;
        if (!want) {
            [view removeFromSuperview];
            continue;
        }
        if (!view) view = [[BKDevErrorView alloc] initWithFrame:root.bounds];
        if (root.subviews.lastObject != view) {
            view.frame = root.bounds;
            [root addSubview:view]; // also brings it to the front
        }
        [view showError];
    }
}

// --- The clock ---

static void dev_tick(void) {
    dev_prune();
    // dev.sh is gone, even if it could not say goodbye: a dev build has nothing to do without it.
    const char *loop = getenv("BK_DEV_PID");
    if (loop && atoi(loop) > 1 && kill((pid_t)atoi(loop), 0) != 0 && errno == ESRCH) _exit(0);

    static struct timespec seen;
    struct stat st;
    int fd = dev_open_file("error.txt", O_RDONLY, &st);
    if (fd < 0) st.st_mtimespec = (struct timespec){0, 0};
    if (st.st_mtimespec.tv_sec != seen.tv_sec || st.st_mtimespec.tv_nsec != seen.tv_nsec) {
        seen = st.st_mtimespec;
        NSData *data = fd >= 0 ? dev_read(fd, st.st_size) : nil;
        g_error = data ? ([[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"") : @"";
        g_dismissed = NO;
    }
    if (fd >= 0) close(fd);
    dev_show_error();
}

__attribute__((constructor)) static void dev_start(void) {
    const char *dir = getenv("BK_DEV_DIR");
    if (!dir || !dir[0]) return;
    g_dir = dev_open_dir(dir);
    if (g_dir < 0) {
        fprintf(stderr, "BloodKit: cannot open BK_DEV_DIR '%s': %s\n", dir, strerror(errno));
        return;
    }
    unlinkat(g_dir, "req", 0); // it was for the app before this one
    static dispatch_source_t watch, timer;
    watch = dispatch_source_create(DISPATCH_SOURCE_TYPE_VNODE, (uintptr_t)g_dir, DISPATCH_VNODE_WRITE, dispatch_get_main_queue());
    dispatch_source_set_event_handler(watch, ^{ @autoreleasepool { dev_request(); } });
    dispatch_resume(watch);
#if !TARGET_OS_IPHONE
    dispatch_async(dispatch_get_main_queue(), ^{ dev_record_launch(); });
#endif
    timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), 150 * NSEC_PER_MSEC, 30 * NSEC_PER_MSEC);
    dispatch_source_set_event_handler(timer, ^{ @autoreleasepool { dev_tick(); } });
    dispatch_resume(timer);
}
