"""Build the real host. Trace builds change temporary copies and leave the checkout alone."""
from pathlib import Path
import shutil
import subprocess

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
MAC = ROOT / "bloodkit/mac"

FRAMEWORKS = """Cocoa Metal QuartzCore CoreText CoreGraphics CoreImage CoreVideo IOSurface
AVFoundation AudioToolbox UniformTypeIdentifiers UserNotifications ImageIO CoreMedia
MediaPlayer Security LocalAuthentication""".split()


def shadow(tmp, name, replacements):
    code = (MAC / name).read_text()
    for needle, replacement in replacements:
        if code.count(needle) != 1:
            raise RuntimeError(f"Expected one trace site in {name} for {needle!r}. Check the current host.")
        code = code.replace(needle, replacement)
    out = tmp / name
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(code)


def build(tmp, trace, wheel_drawable=False, present_hz=0):
    host = MAC
    if (wheel_drawable or present_hz) and not trace:
        raise ValueError("presentation controls need a temporary copy of the host")
    if trace:
        host = tmp
        # Clang resolves #embed relative to bloodkit_metal.m.
        shutil.copyfile(MAC / "shaders.metallib", tmp / "shaders.metallib")
        # window_state.inc includes this header relative to its own folder.
        shutil.copyfile(MAC / "bloodkit_event_ring.h", tmp / "bloodkit_event_ring.h")
        header = '#import "bloodkit_internal.h"'
        include = (header, header + '\n#import "trace.h"')
        shadow(tmp, "bloodkit_appkit.m", [include])
        shadow(tmp, "bloodkit_metal.m", [include])
        if wheel_drawable:
            # Before #141 a wheel without adjacent AppKit views could use the drawable queue.
            # Change just that choice in this control. Each frame must prove it took the requested path.
            shadow(tmp, "appkit/canvas/input_and_drag.inc", [
                ("_hostedMovedAt = CACurrentMediaTime();\n    ev.kind = BK_EV_SCROLL;",
                 "ev.kind = BK_EV_SCROLL;"),
            ])
        shadow(tmp, "appkit/canvas/pacing.inc", [
            ("double dur = link.targetTimestamp - link.timestamp;",
             'bench_mark("tick", now, link.timestamp, link.targetTimestamp);\n'
             '        double dur = link.targetTimestamp - link.timestamp;'),
            ("_pacingDeadlineArmed = YES;",
             '_pacingDeadlineArmed = YES;\n'
             '    bench_mark("arm", CACurrentMediaTime(), (double)ns / NSEC_PER_SEC, _heldEventCount);'),
            ("_releasingFromDeadline = !_presentedInRefresh && _heldEventCount == 1;",
             'bench_mark("deadline", CACurrentMediaTime(), _lastHeldEventTime, _heldEventCount);\n'
             '    _releasingFromDeadline = !_presentedInRefresh && _heldEventCount == 1;'),
        ])
        shadow(tmp, "appkit/window_state.inc", [
            ("} else if ([slot->canvas isPacingHeld]) {",
             '} else if ([slot->canvas isPacingHeld]) {\n'
             '                bench_mark("join", now, ev.kind, ev.x);'),
            ("if (!held) bk_poll_end_wait();",
             'if (ev.kind == BK_EV_MOUSE_DRAGGED || ev.kind == BK_EV_SCROLL) bench_mark(held ? "hold" : "admit", '
             'CACurrentMediaTime(), ev.timestamp_s, ev.x);\n    if (!held) bk_poll_end_wait();'),
        ])
        # Layer resize restores the host's default pool during warm-up. Keep an
        # explicit override in force and still check the live layer at both ends.
        pool = "NSUInteger wantDrawables = bk_tiled_scroll_wanted() ? 2 : 3;"
        shadow(tmp, "metal/03_lifecycle.inc", [(
            pool, pool + "\n    if (bench_requested_drawables) wantDrawables = bench_requested_drawables;"
        ), (
            "[eng->slotCmdBuf[slot] waitUntilCompleted];",
            "double retireStart = CACurrentMediaTime();\n"
            "            [eng->slotCmdBuf[slot] waitUntilCompleted];\n"
            "            bench_retire(retireStart);"
        )])
        # The old probe labelled the return of nextDrawable as a commit. Keep both boundaries.
        minimum = f" afterMinimumDuration:(1.0 / {int(present_hz)}.0)" if present_hz else ""
        shadow(tmp, "metal/05_frame_graph.inc", [(
            "id<CAMetalDrawable> drawable = [layer nextDrawable];",
            "uint64_t cpuStart = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID);\n"
            "    double startAcquire = CACurrentMediaTime();\n"
            "    id<CAMetalDrawable> drawable = [layer nextDrawable];\n"
            "    bench_acquired(startAcquire, CACurrentMediaTime(), cpuStart);"
        ), (
            "[leaving handBackTo:layer after:drawable];\n"
            "            [cmdBuf presentDrawable:drawable];\n"
            "            [cmdBuf commit];",
            "[leaving handBackTo:layer after:drawable];\n"
            "            bench_submit(cmdBuf, drawable);\n"
            f"            [cmdBuf presentDrawable:drawable{minimum}];\n"
            "            [cmdBuf commit];\n"
            "            bench_committed();"
        ), (
            "if (surface) {\n            [cmdBuf commit];",
            "if (surface) {\n"
            "            bench_submit(cmdBuf, nil);\n"
            "            [cmdBuf commit];\n"
            "            bench_committed();"
        )])
    binary = tmp / ("trace" if trace else "plain")
    subprocess.run([
        "xcrun", "--sdk", "macosx", "clang", "-fobjc-arc", "-O2",
        "-Wall", "-Wextra", "-Werror", "-Wno-c23-extensions",
        "-I", HERE, "-I", MAC, HERE / "driver.m", host / "bloodkit_metal.m",
        host / "bloodkit_appkit.m", MAC / "bloodkit_audio.m",
        *(flag for fw in FRAMEWORKS for flag in ("-framework", fw)), "-o", binary,
    ], check=True)
    return binary
