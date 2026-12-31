#!/usr/bin/env python3
"""The agent tools of v0.8.0 without a Blood build: how `bk act` finds what it is told to use, what `--record` answers, and
the recipe for scenes.

The rules live in bloodkit/dev/bloodkit_dev.m, so this compiles that file into a small app with controls of its own and
gives it real `bk act` calls. scripts/test-v080-record-and-act.sh does the rest in a real BloodKit app.
`--only labels,record,capture,frames,cli,recipe` runs a part.
"""
import argparse
import json
import os
from pathlib import Path
import shutil
import struct
import subprocess
import sys
import tempfile
import time

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[1]
SCRIPTS = ROOT / "scripts"
sys.path.insert(0, str(SCRIPTS))
import bk_dev_ctl
import bk_mcp
import look_record

FAILED = []
ENV = dict(os.environ, PATH=os.path.expanduser("~/.blood/bin") + ":/opt/homebrew/bin:" + os.environ.get("PATH", ""), BK_BACKGROUND="1")
for name in ("BK_DEV_DIR", "BK_DEV_RECORD", "BK_RECORD_CAPTURE", "BK_VISUAL_BROKER", "BK_LOOK_SCENE", "BK_DEV_PID"):
    ENV.pop(name, None)

HOST = r"""
#import "bloodkit_dev.m"

static BkWindowSlot g_slot;
static NSView *g_box;
static NSString *g_tree, *g_routes;
BkWindowSlot *bk_slot_get(uint64_t h) { return h == 1 ? &g_slot : NULL; }
uint32_t bk_slot_push_native_text(BkWindowSlot *s, const uint8_t *b, size_t n, uint32_t *len) {
    (void)s;
    printf("text %.*s\n", (int)n, (const char *)b);
    *len = (uint32_t)n;
    return 1;
}
static void publish(void) {
    const char *tree = g_tree.UTF8String, *routes = g_routes.UTF8String;
    bk_dev_publish(1, 0, (const uint8_t *)tree, strlen(tree), (const uint8_t *)"", 0, (const uint8_t *)routes, strlen(routes));
}
/// What takes a tap is told by its number. 3 moves the box ten times, and every place stays for two frames.
void bk_slot_push_event(BkWindowSlot *s, BkEvent ev) {
    (void)s;
    printf("event %u\n", ev.a);
    fflush(stdout);
    if (ev.a != 3) return;
    __block int step = 0;
    [NSTimer scheduledTimerWithTimeInterval:1.0 / 30.0 repeats:YES block:^(NSTimer *t) {
        [g_box setFrameOrigin:NSMakePoint(20 + 16 * ++step, 40)];
        if (step == 10) [t invalidate];
    }];
}
void bk_app_wake_window(uint64_t h) { (void)h; dispatch_async(dispatch_get_main_queue(), ^{ publish(); publish(); }); }

static CVPixelBufferRef colour(uint8_t c) {
    CVPixelBufferRef px = NULL;
    CVPixelBufferCreate(NULL, 320, 200, kCVPixelFormatType_32BGRA, NULL, &px);
    CVPixelBufferLockBaseAddress(px, 0);
    memset(CVPixelBufferGetBaseAddress(px), 40, CVPixelBufferGetBytesPerRow(px) * 200);
    // One pixel in the last row: a sample or a hash of the first rows would miss it
    ((uint8_t *)CVPixelBufferGetBaseAddress(px))[CVPixelBufferGetBytesPerRow(px) * 199 + 319 * 4] = c;
    CVPixelBufferUnlockBaseAddress(px, 0);
    return px;
}

/// A picture of one colour, the first `lines` of 200 lines in white.
static CVPixelBufferRef plain(uint8_t r, uint8_t g, uint8_t b, int lines) {
    CVPixelBufferRef px = NULL;
    CVPixelBufferCreate(NULL, 320, 200, kCVPixelFormatType_32BGRA, NULL, &px);
    CVPixelBufferLockBaseAddress(px, 0);
    for (int y = 0; y < 200; y++) for (int x = 0; x < 320; x++) {
        uint8_t *p = (uint8_t *)CVPixelBufferGetBaseAddress(px) + (size_t)y * CVPixelBufferGetBytesPerRow(px) + x * 4;
        p[0] = y < lines ? 255 : b, p[1] = y < lines ? 255 : g, p[2] = y < lines ? 255 : r, p[3] = 255;
    }
    CVPixelBufferUnlockBaseAddress(px, 0);
    return px;
}

/// FAKE_STREAM=grey or black: what ScreenCaptureKit gives without the permission, or while the display sleeps.
@implementation BKDevRecorder (Fake)
- (void)fakeStreamFrom:(id)content error:(NSError *)error {
    (void)content, (void)error;
    if (objc_getAssociatedObject(self, _cmd)) return; // it asks until it has an answer
    objc_setAssociatedObject(self, _cmd, @YES, OBJC_ASSOCIATION_RETAIN);
    BOOL grey = !strcmp(getenv("FAKE_STREAM"), "grey");
    dispatch_async([self valueForKey:@"queue"], ^{
        CVPixelBufferRef px = grey ? plain(45, 45, 50, 0) : plain(0, 0, 0, 0);
        [self streamed:px at:CACurrentMediaTime()];
        CVPixelBufferRelease(px);
    });
}
@end

/// `record window:N OUT SECS`, as blood-visual takes it: a movie of 1920 x 1080 with the window below at the top left. Its box moves
/// after 0.4 s, or before it begins, or FAKE_BROKER says what else is in it.
static int broker(const char *file) {
    const char *fake = getenv("FAKE_BROKER") ?: "";
    if (!strcmp(fake, "refuses")) return puts("{\"ok\":false,\"error\":\"not today\"}"), 0;
    BOOL late = !strcmp(fake, "late"), window = late || !fake[0];
    usleep(300000);
    AVAssetWriter *writer = [AVAssetWriter assetWriterWithURL:[NSURL fileURLWithPath:@(file)] fileType:AVFileTypeMPEG4 error:NULL];
    AVAssetWriterInput *track = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeVideo outputSettings:@{
        AVVideoCodecKey : AVVideoCodecTypeH264, AVVideoWidthKey : @1920, AVVideoHeightKey : @1080 }];
    AVAssetWriterInputPixelBufferAdaptor *to = [AVAssetWriterInputPixelBufferAdaptor assetWriterInputPixelBufferAdaptorWithAssetWriterInput:track sourcePixelBufferAttributes:nil];
    [writer addInput:track];
    [writer startWriting];
    [writer startSessionAtSourceTime:kCMTimeZero];
    double high = atof(getenv("FAKE_HEIGHT")), k = MIN(1920.0 / 400.0, 1080.0 / high);
    CGColorSpaceRef rgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    for (int i = 0; i < 90; i++) {
        CVPixelBufferRef px = NULL;
        CVPixelBufferCreate(NULL, 1920, 1080, kCVPixelFormatType_32BGRA, NULL, &px);
        CVPixelBufferLockBaseAddress(px, 0);
        CGContextRef c = CGBitmapContextCreate(CVPixelBufferGetBaseAddress(px), 1920, 1080, 8, CVPixelBufferGetBytesPerRow(px), rgb, kCGBitmapByteOrder32Little | (CGBitmapInfo)kCGImageAlphaPremultipliedFirst);
        double all = !strcmp(fake, "grey") ? 45.0 / 255.0 : 0.0;
        CGContextSetRGBFillColor(c, all, all, all ? 50.0 / 255.0 : 0.0, 1);
        CGContextFillRect(c, CGRectMake(0, 0, 1920, 1080));
        if (window) {
            CGContextSetRGBFillColor(c, 1, 1, 1, 1);
            CGContextFillRect(c, CGRectMake(0, 1080.0 - high * k, 400.0 * k, high * k));
            CGContextSetRGBFillColor(c, 1, 0.2, 0.2, 1);
            CGContextFillRect(c, CGRectMake((20 + 16 * MAX(late ? 10 : 0, MIN(10, i - 11))) * k, 1080.0 - (high - 40.0) * k, 60 * k, 60 * k));
        }
        CGContextRelease(c);
        CVPixelBufferUnlockBaseAddress(px, 0);
        while (!track.readyForMoreMediaData) usleep(1000);
        [to appendPixelBuffer:px withPresentationTime:CMTimeMake(i, 30)];
        CVPixelBufferRelease(px);
    }
    [track markAsFinished];
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [writer finishWritingWithCompletionHandler:^{ dispatch_semaphore_signal(done); }];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    usleep(1500000);
    return puts("{\"ok\":true,\"frames\":90}"), 0;
}

int main(int argc, char **argv) { @autoreleasepool {
    if (argc == 5 && !strcmp(argv[1], "record")) return broker(argv[3]);
    if (argc > 1 && !strcmp(argv[1], "blank")) { // blank R G B LINES
        CVPixelBufferRef px = plain((uint8_t)atoi(argv[2]), (uint8_t)atoi(argv[3]), (uint8_t)atoi(argv[4]), atoi(argv[5]));
        return puts((dev_blank(px) ?: @"a picture").UTF8String), 0;
    }
    if (argc > 1 && !strcmp(argv[1], "frames")) { // frames DIR: the same picture twice counts once
        g_dir = open(argv[2], O_RDONLY | O_DIRECTORY);
        BKDevRecorder *r = [BKDevRecorder new];
        r.title = @"Test";
        double at = CACurrentMediaTime() - 1.0;
        for (const char *c = "AABBBCAAAC"; *c; c++, at += 1.0 / 60.0) { CVPixelBufferRef px = colour((uint8_t)*c); [r take:px at:at]; CVPixelBufferRelease(px); }
        [r finish:^(NSDictionary *summary, NSString *error) {
            NSMutableDictionary *out = [summary ?: @{ @"error" : error ?: @"" } mutableCopy];
            out[@"times"] = [[r valueForKey:@"kept"] valueForKey:@"at"];
            puts([[NSString alloc] initWithData:[NSJSONSerialization dataWithJSONObject:out options:0 error:NULL] encoding:NSUTF8StringEncoding].UTF8String);
            exit(0);
        }];
        [NSRunLoop.mainRunLoop run];
    }
    [NSApplication sharedApplication];
    NSApp.activationPolicy = NSApplicationActivationPolicyAccessory;
    NSWindow *win = [[NSWindow alloc] initWithContentRect:NSMakeRect(80, 80, 400, 200) styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    win.title = @"Host";
    win.contentView.wantsLayer = YES;
    if (getenv("FAKE_STREAM")) {
        win.appearance = [NSAppearance appearanceNamed:NSAppearanceNameAqua];
        win.contentView.layer.backgroundColor = NSColor.whiteColor.CGColor;
        method_exchangeImplementations(class_getInstanceMethod(BKDevRecorder.class, @selector(streamFrom:error:)), class_getInstanceMethod(BKDevRecorder.class, @selector(fakeStreamFrom:error:)));
        setenv("FAKE_HEIGHT", [NSString stringWithFormat:@"%g", win.frame.size.height].UTF8String, 1);
    }
    g_box = [[NSView alloc] initWithFrame:NSMakeRect(20, 40, 60, 60)];
    g_box.wantsLayer = YES;
    g_box.layer.backgroundColor = NSColor.systemRedColor.CGColor;
    [win.contentView addSubview:g_box];
    [win orderBack:nil];
    g_slot.window = (id)win;
    g_tree = [NSString stringWithContentsOfFile:@(argv[1]) encoding:NSUTF8StringEncoding error:NULL];
    g_routes = [NSString stringWithContentsOfFile:@(argv[2]) encoding:NSUTF8StringEncoding error:NULL];
    publish();
    puts("ready");
    fflush(stdout);
    [NSApp run];
} }
"""

# role, id, label, enabled, what it takes
CONTROLS = [
    ("textbox", "find", "Search library", True, "type"),
    ("button", "save", "Save", True, "tap"),
    ("button", "save_copy", "Save", True, "tap"),
    ("button", "move", "Move the box", True, "tap"),
    ("button", "archive", "Archive", True, "tap"),
    ("button", "Tasks", "All of them", True, "tap"),
    ("row", "r7", "Tasks", True, "tap"),
    ("button", "name_a", "Name", True, "tap"),
    ("button", "name_b", "name", True, "tap"),
    ("button", "old", "Restore", False, "tap"),
    ("button", "new", "Restore", True, "tap"),
    ("button", "off", "Switched off", False, "tap"),
    ("textbox", "note", "Note", True, "type"),
    ("button", "note_info", "Note", True, "tap"),
]


def check(ok, what):
    print(("ok    " if ok else "FAIL  ") + what, flush=True)
    if not ok:
        FAILED.append(what)


def number(control):
    return next(i for i, c in enumerate(CONTROLS) if c[1] == control)


def compile_host(tmp):
    (tmp / "host.m").write_text(HOST)
    done = subprocess.run(["xcrun", "--sdk", "macosx", "clang", "-fobjc-arc", "-Wall", "-Wextra", "-Werror", "-mmacosx-version-min=14.0",
                           "-I" + str(ROOT / "bloodkit/dev"), "-I" + str(ROOT / "bloodkit/mac"), str(tmp / "host.m"),
                           str(SCRIPTS / "gallery/mac_capture.m"), "-framework", "AppKit",
                           "-framework", "QuartzCore", "-o", str(tmp / "host")], capture_output=True, text=True)
    if done.returncode:
        sys.exit("the host doesn't compile:\n" + done.stderr)
    return tmp / "host"


class App:
    """The host with the controls above, and `bk act` for it."""

    def __init__(self, tmp, host, **env):
        self.state = Path(tempfile.mkdtemp(prefix="state-", dir=tmp))
        nodes = [dict(role=r, id=i, ref="r%d" % n, label=l, value="", enabled=on, bounds=[0, 20 * n, 100, 20], selected=False, focused=False, list="")
                 for n, (r, i, l, on, _) in enumerate(CONTROLS)]
        kinds = {"tap": 23, "type": 30}
        routes = [dict(ref="r%d" % n, id=i, verb=v, enabled=on, kind=kinds[v], a=n, b=0, c=0, d=1) for n, (_, i, _, on, v) in enumerate(CONTROLS)]
        (tmp / "tree.json").write_text(json.dumps({"app": "Host", "page": "p", "sheet": "", "lists": [], "groups": [{"name": "content", "nodes": nodes}]}))
        (tmp / "routes.json").write_text(json.dumps(routes))
        self.env = dict(ENV, BK_DEV_DIR=str(self.state), **env)
        self.out = open(tmp / (self.state.name + ".log"), "w+")
        self.run = subprocess.Popen([str(host), str(tmp / "tree.json"), str(tmp / "routes.json")], env=self.env, stdout=self.out, stderr=subprocess.STDOUT)
        self.said(lambda text: "ready" in text)

    def said(self, enough=lambda text: True):
        until = time.monotonic() + 10
        while time.monotonic() < until:
            self.out.seek(0)
            text = self.out.read()
            if enough(text):
                return text
            time.sleep(0.01)
        sys.exit("the host says only: " + text)

    def bk(self, *words, **more):
        return subprocess.run([str(ROOT / "bin/bk"), *words], env=dict(self.env, **more), cwd=ROOT, capture_output=True, text=True)

    def act(self, *words):
        """The exit code, what was used by its number, and what bk said."""
        before = len(self.said())
        done = self.bk("act", *words)
        events = [int(line.split()[1]) for line in self.said()[before:].splitlines() if line.startswith("event ")]
        return done.returncode, events, done.stderr

    def __enter__(self):
        return self

    def __exit__(self, *_):
        self.run.kill()
        self.run.wait()
        self.out.close()


def labels(tmp, host):
    with App(tmp, host) as app:
        nodes = json.loads(app.bk("a11y", "--json").stdout)["nodes"]
        refs = {n["id"]: n["ref"] for n in nodes}
        check(len(nodes) == len(CONTROLS) and all(r.startswith("@e") for r in refs.values()) and len(set(refs.values())) == len(nodes),
              "every control has a short ref of its own: " + " ".join(list(refs.values())[:3]) + " …")

        def uses(control, *words):
            code, events, said = app.act(*words)
            check(code == 0 and events == [number(control)], "act %s uses %s%s" % (" ".join(json.dumps(w) if " " in w else w for w in words), control, "" if code == 0 else ": " + said.strip()))

        def refuses(words, *parts):
            code, events, said = app.act(*words)
            check(code == 1 and not events and all(p in said for p in parts), "act %s does nothing and says: %s" % (" ".join(words), said.strip()))

        uses("archive", "tap", refs["archive"])
        uses("save", "tap", "save")
        uses("Tasks", "tap", "Tasks")                   # the id, and not the row that is called so
        uses("archive", "tap", "Archive")
        uses("archive", "tap", "aRCHIVE")
        uses("name_a", "tap", "Name")                   # as it is written, before any other way
        uses("new", "tap", "Restore")                   # the other one can't be used
        uses("find", "type", "Search library", "rust")
        check("text rust\n" in app.said(), "and the text arrives")
        both = ("@e", 'button id="save" in content', 'button id="save_copy" in content', refs["save"], refs["save_copy"])
        refuses(["tap", "Save"], "several controls", *both)
        refuses(["tap", "SAVE"], "several controls", *both)
        refuses(["click", "Save"], "several controls", *both)
        refuses(["drag", "Save", "Archive"], "several controls", *both)
        refuses(["drag", "Archive", "Save"], "doesn't take drag")  # only the sidebar and lists that can be reordered do
        refuses(["tap", "NAME"], refs["name_a"], refs["name_b"])
        refuses(["type", "Note", "x"], refs["note"] + ' textbox id="note"', refs["note_info"] + ' button id="note_info"')
        refuses(["tap", "Switched off"], "is disabled")
        refuses(["tap", "Search library"], "doesn't take tap")
        refuses(["tap", "Nowhere"], 'has the ref, id or label "Nowhere"')
        refuses(["tap", ""], "nothing on screen")

        # The same through MCP
        os.environ["BK_DEV_DIR"] = str(app.state)
        server = bk_mcp.Server(ROOT, "", "")
        check(server.act("tap", "Archive").startswith("ok frames="), "bk_act of bk mcp takes a label too")
        try:
            server.act("drag", "Archive")
            check(False, "bk_act needs to know where a drag goes")
        except bk_mcp.Problem as said:
            check("to" in str(said), "bk_act needs to know where a drag goes")
        del os.environ["BK_DEV_DIR"]


def png_size(path):
    data = path.read_bytes()
    assert data[:8] == b"\x89PNG\r\n\x1a\n", path
    return struct.unpack(">II", data[16:24])


SUMMARY = {"sheet_path": str, "capture_mode": str, "frames_captured": int, "frames_changed": int, "frames_shown": int, "duration_ms": int,
           "last_change_ms": int, "action": dict}


def record(tmp, host):
    with App(tmp, host, BK_RECORD_CAPTURE="window") as app:
        app.bk("act", "--record", str(tmp / "first.png"), "tap", "Archive")  # until the new window itself is at rest
        sheet = tmp / "deep/er/moved.png"
        done = app.bk("act", "--record", str(sheet), "--mp4", "tap", "Move the box")
        check(done.returncode == 0, "act --record" + done.stderr if done.returncode else "act --record makes the folder for its picture")
        out = json.loads(done.stdout)
        check(all(type(out.get(k)) is t for k, t in SUMMARY.items()) and out["sheet_path"] == str(sheet), "the JSON has " + ", ".join(SUMMARY))
        check(out["capture_mode"] == "window-backing" and "note" in out and "not with ScreenCaptureKit" in out["note"] and out["note"] in done.stderr,
              "without ScreenCaptureKit the JSON and stderr say so: " + out.get("note", ""))
        check(3 <= out["frames_changed"] <= 10 < out["frames_captured"] and out["frames_shown"] == out["frames_changed"] + 1,
              "ten moves in %(frames_captured)d frames are %(frames_changed)d changed ones" % out)
        check(200 <= out["last_change_ms"] <= 1500 and out["last_change_ms"] + 300 <= out["duration_ms"] <= 4000,
              "the last change was at %(last_change_ms)d ms, and it ends at rest after %(duration_ms)d ms" % out)
        width, height = png_size(sheet)
        check(width > 500 and height > 200 and sheet.stat().st_size > 5000, f"the sheet has {width} x {height} pixels")
        check(out["mp4_path"] == str(sheet.with_suffix(".mp4")) and b"avc1" in Path(out["mp4_path"]).read_bytes(), "the movie is H.264")
        check(out["action"]["verb"] == "tap" and app.run.poll() is None, "the app goes on running")

        out = json.loads(app.bk("act", "tap", "Archive", "--record=" + str(tmp / "still.png")).stdout)
        check(out["frames_changed"] == 0 and out["frames_shown"] == 1 and out["last_change_ms"] == 0 and "Nothing in the window changed." in out["note"],
              "what moves nothing is one picture and a note")
        done = app.bk("act", "--record", str(tmp / "no.png"), "tap", "Save")
        check(done.returncode == 1 and "several controls" in done.stderr and not (tmp / "no.png").exists(), "an action that fails leaves no picture")
        left = [p.name for p in app.state.iterdir() if p.name.startswith((".", "record", "req"))]
        check(not left and app.act("tap", "Archive")[0] == 0, "and nothing goes on recording" + (": " + ", ".join(left) if left else ""))

    with App(tmp, host) as app:
        done = app.bk("act", "--record", str(tmp / "stream.png"), "tap", "Move the box")
        out = json.loads(done.stdout or "{}")
        check(done.returncode == 0 and out["frames_changed"] > 1 and (out["capture_mode"] == "sck" or "ScreenCaptureKit: " in out.get("note", "") or out["capture_mode"] == "broker"),
              "with what this Mac allows: %s, %d changed frames%s" % (out.get("capture_mode"), out.get("frames_changed", 0), ". " + out["note"] if "note" in out else ""))


def capture(tmp, host):
    """What ScreenCaptureKit and the capture broker give has to be the window, and the JSON says which way it was."""
    def blank(*colour, lines=0):
        return subprocess.run([str(host), "blank", *map(str, colour), str(lines)], capture_output=True, text=True).stdout.strip()

    check("grey" in blank(45, 45, 50) and "grey" in blank(45, 45, 50, lines=8), "macOS 27's grey is no picture, also with a line in it: " + blank(45, 45, 50))
    check("black" in blank(0, 0, 0) and "black" in blank(5, 5, 5), "nor is black: " + blank(0, 0, 0))
    check({blank(45, 45, 50, lines=20), blank(0, 0, 0, lines=4), blank(30, 30, 30), blank(52, 52, 52), blank(255, 255, 255)} == {"a picture"}, "a dark page is one")

    def go(app, name, code=0, **env):
        sheet = tmp / (name + ".png")
        done = app.bk("act", "--record", str(sheet), "--mp4", "tap", "Move the box", **env)
        out = json.loads(done.stdout or "{}")
        ok = done.returncode == code and (code or png_size(sheet)[0] > 500 and out["note"] in done.stderr and Path(out["mp4_path"]).stat().st_size > 1000)
        return ok, out, (out.get("note", "") or done.stderr.strip()) if not code else "" if sheet.exists() else done.stderr.strip()

    apps = {}
    movies = lambda: {n for n in os.listdir(tempfile.gettempdir()) if n.startswith("bk-record-")}
    had = movies()
    try:
        for name, env in {"": {}, "grey": dict(FAKE_STREAM="grey"), "black": dict(FAKE_STREAM="black"), "bad": dict(FAKE_STREAM="grey", FAKE_BROKER="grey"),
                          "late": dict(FAKE_STREAM="grey", FAKE_BROKER="late"), "refuses": dict(FAKE_STREAM="grey", FAKE_BROKER="refuses")}.items():
            apps[name] = App(tmp, host, **{"BK_VISUAL_BROKER": str(host) if name in ("black", "bad", "late", "refuses") else "0", **env})
        for app in apps.values():
            app.bk("act", "--record", str(tmp / "first.png"), "tap", "Archive", BK_RECORD_CAPTURE="window")
        ok, out, said = go(apps["grey"], "grey")
        check(ok and out["capture_mode"] == "window-backing" and "it shows nothing but the grey" in said and 3 <= out["frames_changed"] <= 10, "a grey stream is not taken: " + said)
        ok, out, said = go(apps["black"], "black")
        check(ok and out["capture_mode"] == "broker" and "it shows nothing but black" in said and out["frames_changed"] == 10 and out["frames_shown"] == 11,
              "a black one neither, and the broker takes its place: %s changed, %s" % (out.get("frames_changed"), said))
        check(ok and 250 <= out["last_change_ms"] <= 600 and out["last_change_ms"] <= out["duration_ms"], "its times count from the action: the last change was at %s ms" % out.get("last_change_ms"))
        ok, out, said = go(apps["bad"], "bad")
        check(ok and out["capture_mode"] == "window-backing" and "it shows nothing but the grey" in said.split("no help: ")[-1], "a broker that shows grey is not taken: " + said)
        ok, out, said = go(apps["late"], "late")
        check(ok and out["capture_mode"] == "window-backing" and "The capture broker was no help: it begins when all is over" in said, "one that begins too late: " + said)
        ok, out, said = go(apps["refuses"], "refuses")
        check(ok and out["capture_mode"] == "window-backing" and "The capture broker was no help: not today" in said, "one that refuses: " + said)
        for words, app, env in (("there is none here", "grey", dict(BK_RECORD_CAPTURE="broker")), ("the grey", "grey", dict(BK_RECORD_CAPTURE="sck")),
                                ("not today", "refuses", dict(BK_RECORD_CAPTURE="broker")), ("is sck, broker or window", "", dict(BK_RECORD_CAPTURE="photo"))):
            ok, _, said = go(apps[app], "no", 1, **env)
            check(ok and words in said, "BK_RECORD_CAPTURE=%s allows nothing else: %s" % (env["BK_RECORD_CAPTURE"], said))
        left = [p.name for a in apps.values() for p in a.state.iterdir() if p.name.startswith((".", "record", "req"))]
        left += movies() - had
        check(not left and all(a.run.poll() is None for a in apps.values()), "no file is left, and the apps go on running" + " ".join(left))

        # The broker of this Mac, if it has one (and the screen is not locked)
        if os.path.exists("/tmp/blood-visual.sock") and os.access(os.path.expanduser("~/.local/bin/blood-visual"), os.X_OK):
            ok, out, said = go(apps[""], "broker", BK_RECORD_CAPTURE="broker", BK_VISUAL_BROKER="1")
            if not ok and "screen_locked" in said:
                print("skip  this Mac's capture broker reports screen_locked")
            else:
                check(ok and out["capture_mode"] == "broker" and out["frames_changed"] > 3, "the broker of this Mac: %s changed frames of %s" % (out.get("frames_changed"), out.get("frames_captured"))
                      if ok else "the broker of this Mac: " + said)
        else:
            print("skip  this Mac has no capture broker")
    finally:
        for app in apps.values():
            app.__exit__()


def frames(tmp, host):
    folder = tmp / "frames"
    folder.mkdir()
    out = json.loads(subprocess.run([str(host), "frames", str(folder)], env=ENV, capture_output=True, text=True, timeout=20).stdout)
    # A A B B B C A A A C: B, C, A and C again are changes
    check(out["frames_captured"] == 10 and out["frames_changed"] == 4, "10 frames, of which 4 differ from the one before, by one pixel")
    check([round(t * 60) for t in out["times"]] == [0, 2, 5, 6, 9], "each has its own time: " + " ".join("+%d ms" % round(t * 1000) for t in out["times"]))
    check(png_size(folder / "record.png")[0] > 0, "and they are on the sheet")


def cli(_tmp, _host):
    take = bk_dev_ctl.take_record
    here = os.getcwd()
    check(take(["act", "--record", "a.png", "click", "X"]) == (["act", "click", "X"], here + "/a.png", None), "--record before the action")
    check(take(["act", "click", "X", "--record=a.png", "--mp4"]) == (["act", "click", "X"], here + "/a.png", here + "/a.mp4"), "--record and --mp4 after it")
    check(take(["act", "--mp4", "/b/c.mp4", "--record", "a.png", "drag", "X", "Y"])[2] == "/b/c.mp4", "--mp4 with a file")
    check(take(["act", "type", "f", "--", "--record"]) == (["act", "type", "f", "--", "--record"], None, None), "what comes after -- is text")

    def refused(call, *args):
        try:
            call(*args)
        except bk_dev_ctl.Usage as said:
            return str(said).strip().splitlines()[-1]
        return ""

    for words in (["act", "--record", "click", "X"], ["act", "--record"], ["act", "--mp4", "click", "X"], ["act", "--record", "a.png", "--mp4=a.mov", "click", "X"]):
        check(refused(take, words) != "", "bk %s: %s" % (" ".join(words), refused(take, words)))
    opts, acts = look_record.parse(["--record", "--act", "click 'New List'", "--act", "drag Travel Work --before", "--out", "x.png", "--mp4"])
    check([a.verb for a in acts] == ["click", "drag"] and acts[0].target == "New List" and acts[1].before and opts.record == 0.0, "bk look mac --record --act …")
    check(opts.out == here + "/x.png" and opts.mp4 == here + "/x.mp4", "and its files")
    check(look_record.parse(["--record", "1.5"])[0].record == 1.5, "--record 1.5")
    for words in (["--record", "0"], ["--record", "31"], ["--record", "--act", "jump X"], ["--record", "--act", "click 'X"], ["--record", "--out", "x.gif"]):
        check(refused(look_record.parse, words) != "", "bk look mac %s: %s" % (" ".join(words), refused(look_record.parse, words)))
    for words, said in ((["look", "ios", "--record"], "--record is only for 'bk look mac'"), (["look", "mac", "--act", "click X"], "--act goes with --record"),
                        (["act", "jump", "X"], "say tap, type, scroll, click or drag after act")):
        done = subprocess.run([str(ROOT / "bin/bk"), *words], env=ENV, cwd=ROOT, capture_output=True, text=True)
        check(done.returncode == 2 and said in done.stderr, "bk %s: %s" % (" ".join(words), done.stderr.splitlines()[0] if done.stderr else ""))


def recipe(tmp, _host):
    def bk(*words, cwd=ROOT):
        return subprocess.run([str(ROOT / "bin/bk"), *words], env=ENV, cwd=cwd, capture_output=True, text=True)

    folder = ROOT / "recipes/scene-fixtures"
    done = bk("recipe", "list", "scene")
    check(done.returncode == 0 and done.stdout.startswith("scene-fixtures — "), "bk recipe list scene: " + done.stdout.strip())
    done = bk("recipe", "show", "scene-fixtures")
    check(done.returncode == 0 and all(p in done.stdout for p in ("pub fn feed_url(", "BK_LOOK_SCENE", "SCENE_FIXTURES", "fx.net_get(", "pub fn draw(")), "bk recipe show scene-fixtures")
    check("test \"" not in done.stdout and str(ROOT) not in done.stdout, "without its tests and without a path of this Mac")

    def stories(scene):
        return json.loads((folder / "fixtures" / scene / "stories.json").read_text())["stories"]

    many = stories("many")
    check(len(many) >= 3 and len({s["id"] for s in many}) == len(many) and all(set(s) == {"id", "title", "by"} for s in many) and stories("empty") == [],
          "its fixtures: many has %d stories, empty has none" % len(many))
    try:
        stories("broken")
        check(False, "broken can't be read")
    except ValueError:
        check(True, "broken can't be read")
    shown = {line.split("`")[1] for line in (folder / "README.md").read_text().splitlines() if line.startswith("| `")}
    check(shown == {p.name for p in (folder / "fixtures").iterdir()}, "its README names each scene: " + ", ".join(sorted(shown)))

    # It is an app that `bk` builds where it lies. The build goes to a copy here.
    copy = tmp / "scene-fixtures"
    shutil.copytree(folder, copy, ignore=shutil.ignore_patterns("build"))
    done = bk("audit", "--bloodkit", str(ROOT), "--json", cwd=copy)
    report = json.loads(done.stdout) if done.returncode in (0, 1) else {}
    check(done.returncode == 0 and report.get("frames", 0) > 0, "bk audit --bloodkit: %s frames without a fault%s" % (report.get("frames"), done.stderr[-400:]))
    done = bk("audit", cwd=copy)
    check(done.returncode == 1 and "has no BloodKit" in done.stderr, "without --bloodkit it says what is missing")


PARTS = {"labels": labels, "record": record, "capture": capture, "frames": frames, "cli": cli, "recipe": recipe}


def main():
    p = argparse.ArgumentParser()
    p.add_argument("--only", default=",".join(PARTS))
    wanted = p.parse_args().only.split(",")
    tmp = Path(tempfile.mkdtemp(prefix="bk-v080-dx."))
    try:
        host = compile_host(tmp) if {"labels", "record", "capture", "frames"} & set(wanted) else None
        for part in wanted:
            print(f"--- {part}", flush=True)
            PARTS[part](tmp, host)
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    if FAILED:
        print(f"v0.8.0 agent tools: {len(FAILED)} failed", file=sys.stderr)
        return 1
    print("v0.8.0 agent tools: all passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
