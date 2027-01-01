"""Install Cadence's hooks only in a generated bk new app."""
from pathlib import Path
import json
import runpy
import shlex
import shutil
import subprocess
import tempfile

SRC = Path(__file__).resolve().parent
HERE = SRC.parent
ROOT = HERE.parents[1]
NATIVE = ROOT / "build/media-transport/native"
CLEAR = runpy.run_path(str(HERE.parent / "segmented-control/build.py"))
SHARED = CLEAR["SHARED"]
FOLIO = HERE.parent / "context-menu/apple"
replace = SHARED["replace"]
excerpt = CLEAR["excerpt"]


def hardware(kit):
    CLEAR["keyboard"](kit)
    # Keep Prism's navigation handling and use the demo keys in place of 1–3.
    path = kit / "ios/private/20_control_sync_and_events.inc"
    def cases(keys):
        return "\n".join(f"                case UIKeyboardHIDUsageKeyboard{k}: code = {n}; break;" for k, n in keys)
    replace(path, cases([("1", 18), ("2", 19), ("3", 20)]),
            cases([("Spacebar", 49), ("A", 0), ("B", 11), ("M", 46), ("V", 9)]))
    # Zero is the valid physical key code for A.
    replace(path, "            if (code) {\n                BkEvent ev = {0};",
            "            if (code || keyCode == UIKeyboardHIDUsageKeyboardA) {\n                BkEvent ev = {0};")


def geometry(kit):
    # The demo fills the page with a night photograph, including under
    # the status bar. Give UIKit the correct contrast from launch.
    launch = "    <key>UILaunchScreen</key><dict/>"
    replace(NATIVE / "scripts/build-ios.sh", launch,
            launch + "\n    <key>UIUserInterfaceStyle</key><string>Dark</string>")
    # Same hinge observer and canvas-local origin convention as Folio.
    replace(kit / "src/ui_inputs.blood", "pub struct UiFrameInputs {", """pub struct UiFrameInputs {
    pub unfolded: bool = false
    pub deck_origin: Point = Point.new(0.0, 0.0)""")
    replace(kit / "src/ui_runtime.blood", "pub struct UiWindowRuntime {", """pub struct UiWindowRuntime {
    deck_area: Rect = Rect.zero()
    unfolded: bool = false""")
    replace(kit / "src/ui_runtime_events.blood", "    let next = UiFrameInputs.empty()",
            "    let next = UiFrameInputs.empty()\n    next.unfolded = inp.unfolded\n    next.deck_origin = inp.deck_origin")
    for name, host in (("events", "app"), ("ios_run", "host")):
        path = kit / f"src/ui_runtime_{name}.blood"
        marker = "        ui_dev_event(mut rt, ev.kind, ev.a)"
        replace(path, marker, marker + """
        if ev.kind == 0x464F4C44u32 {
            rt.unfolded = ev.a != 0u32
            inp.unfolded = rt.unfolded
            continue
        }""")
        marker = "    inp.clock.now_s = host_wall_clock_seconds()"
        replace(path, marker, marker + f"\n    inp.reduce_motion = ctx_reduce_motion({host}.ctx)\n"
                "    inp.unfolded = rt.unfolded\n    inp.deck_origin = Point.new(rt.deck_area.x, rt.deck_area.y)")
    ios = kit / "ios/private/11_metal_canvas_and_surfaces.inc"
    marker = "    // Register iOS 17+ trait observation (Display Scale, Size Classes). The view controller watches"
    replace(ios, marker, (FOLIO / "hinge.inc").read_text() + "\n" + marker)
    replace(kit / "src/ui_header.blood",
            "if page.header is .Some(_) { HNAV_LARGE_NEVER } else { HNAV_LARGE_ALWAYS }",
            'if page.header is .Some(_) || page.title == "" { HNAV_LARGE_NEVER } else { HNAV_LARGE_ALWAYS }')


def controls(kit):
    source = kit / "src"
    env = excerpt((HERE.parent / "color-picker/apple/input.blood").read_text(),
                  "@derive(Copy)\npub struct IrisEnvironment", "/// Divide")
    env = env.replace("Iris", "Deck").replace("iris", "deck")
    (source / "deck_input.blood").write_text("namespace bloodkit\n\n" + env + (SRC / "input.blood").read_text())
    for name in ("ui_plan", "ui_builders"):
        marker = "    pub regions: Vec<UiCanvasRegion> = Vec.new()"
        replace(source / f"{name}.blood", marker, marker + "\n    pub transports: Vec<TransportBar> = Vec.new()")
    marker = "    c.regions = std.mem.take(mut cv.regions)"
    replace(source / "ui_canvas.blood", marker, marker + "\n    c.transports = std.mem.take(mut cv.transports)")
    replace(source / "ui_plan.blood", "pub struct UiCanvasRegion {", """pub struct UiCanvasRegion {
    pub mix: bool = false
    pub chosen: bool = false""")
    canvas = source / "ui_runtime_canvas.blood"
    # Use the artwork's backing color while the texture loads, including
    # the strips under the bars where a central photo glyph would be clipped.
    marker = "    ctx_add_rect_over_images(mut ctx, layer, r, ctx.palette.surface_subtle, radius)"
    replace(canvas, marker, """    if c.tint is .Custom(backing) {
        ctx_add_rect_over_images(mut ctx, layer, r, backing, radius)
        return
    }
""" + marker)
    marker = "    if quiet { ctx_pop_decorative(mut ctx) }"
    replace(canvas, marker, marker + "\n    for part in c.transports.view_of() { ui_draw_transport(mut rt, mut ctx, cr, part) }")
    replace(canvas, "ui_canvas_region(mut rt, mut ctx, layer, cr, part)",
            "ui_canvas_region(mut rt, mut ctx, if c.transports.len() > 0u64 { LAYER_GLASS_CHROME } else { layer }, cr, part)")
    marker = "    hr.no_scroll_cancel = area.drags"
    replace(canvas, marker, marker + "\n    if area.mix { hr.role = AX_ROLE_RADIO; hr.selected = area.chosen }")
    replace(canvas, "    if rt.canvas_hold is .None { return false }", """    if ev.kind == EV_FOCUS_CHANGED && ev.a == 0u32 ||
        (ev.kind == EV_TOUCH_BEGAN && ev.c == 0u32) {
        ui_canvas_drag_end(mut rt, mut presses, at)
        return false
    }
    if rt.canvas_hold is .None { return false }""")
    replace(canvas, "EdgeInsets.new(if titled { room.top }",
            "EdgeInsets.new(if titled || (picture && ctx.is_ios_platform) { room.top }")


def playback(kit):
    shutil.copy2(SRC / "simulator-output.m", NATIVE / "scripts")
    marker = 'plutil -lint -s "$APP_DIR/Info.plist"'
    replace(NATIVE / "scripts/build-ios.sh", marker, r'''if [[ "$SDK" == iphonesimulator ]]; then
    xcrun --sdk macosx clang -fobjc-arc -framework Foundation -framework AVFAudio \
        "$ROOT/scripts/simulator-output.m" -o "$OUT_DIR/simulator-output"
    if ! "$OUT_DIR/simulator-output"; then
        echo "Cadence: host audio unavailable. Use Play muted or rebuild after restoring the output."
        plutil -insert CadenceOutputUnavailable -bool YES "$APP_DIR/Info.plist"
    fi
fi
''' + marker)
    source = kit / "mac/bloodkit_audio.m"
    marker = "void bk_audio_window_destroyed(uint64_t handle) {"
    replace(source, marker, (SRC / "audio.inc").read_text() + "\n" + marker + "\n    cadence_window_closed(handle);")
    marker = "pub extern service BkHost {"
    replace(kit / "src/ffi.blood", marker, marker + '''
    fn cadence_open(dir: [u8], muted: u32) -> u32 = "bk_cadence_open"
    fn cadence_set(id: u32, time: f64, gain: f32, second: u32, running: u32) = "bk_cadence_set"
    fn cadence_time(id: u32) -> f64 = "bk_cadence_time"
    fn cadence_close(id: u32) = "bk_cadence_close"''')


def metal(kit):
    common = excerpt((FOLIO / "surface.blood").read_text(), "priv fn ui_panel_surface", "priv fn menu_text")
    common = common.replace("ui_panel_surface", "ui_deck_surface").replace("opacity: f32", "lift: f32")
    common = common.replace("w: opacity", "w: 1.0").replace("z: radius, w: 0.0", "z: radius, w: lift")
    (kit / "src/deck_surface.blood").write_text("namespace bloodkit\n\n" + common + (SRC / "surface.blood").read_text())
    shader = kit / "shaders/liquid_glass.metal"
    glass = CLEAR["label_band"](SHARED["metal_optics"]()) + (HERE.parent / "toast/apple/lens.metal").read_text()
    marker = "fragment float4 uiSurfaceFragment("
    replace(shader, marker, glass + (SRC / "play.metal").read_text() + "\n" + marker)
    replace(shader, "    float mode = in.params0.z;", """    float mode = in.params0.z;
    if (mode == 11.0) return cadencePlay(in);
    if (mode == 1.0 && in.params4.x == 1.0) return toastPixel(in, sceneTex, glassMipTex);""")


def stage(packages, target):
    packages(NATIVE)
    with tempfile.TemporaryDirectory(dir=NATIVE.parent) as folder:
        fresh = Path(folder) / "native"
        subprocess.run([ROOT / "bin/bk", "new", "Cadence", "dev.bloodkit.cadence", fresh],
                       cwd=ROOT, stdout=subprocess.DEVNULL, check=True)
        shutil.copytree(fresh, NATIVE, dirs_exist_ok=True)
    kit = NATIVE / "vendor/bloodkit"
    app = NATIVE / "cadence"
    for path in ("state.blood", "draw.blood", "tests.blood"):
        shutil.copy2(SRC / path, app / "src")
    track = json.dumps((HERE / "art/Pacific.json").read_text(), ensure_ascii=False)
    (app / "src/recording.blood").write_text("namespace cadence\n\nfn recording() -> str { " + track + " }\n")
    replace(NATIVE / "workspace.blood", '"vendor/bloodkit"]', '"vendor/bloodkit", "contextmenu", "core"]')
    replace(app / "package.blood", ".Scheduler]", ".Scheduler, .Process]")
    deps = 'Dep { name: "contextmenu" }, Dep { name: "transport" }'
    replace(app / "package.blood", "deps: [", "deps: [" + deps + ",")
    replace(kit / "package.blood", 'name: "bloodkit"', 'name: "bloodkit"\n    deps: [' + deps + ']')
    marker = "std.sys.SystemEnv } {$" + "{WORK_START}"
    replace(NATIVE / "scripts/gen-entry.sh", marker, marker.replace("SystemEnv", "SystemEnv, std.sys.SystemProcess"), expected=2)
    replace(NATIVE / "scripts/audit.sh", "bloodkit.BkDbHost, std.sys.SystemEnv } {",
            "bloodkit.BkDbHost, std.sys.SystemEnv, std.sys.SystemProcess } {")
    media = NATIVE / "media"
    shutil.copytree(HERE / "art", media, dirs_exist_ok=True, ignore=shutil.ignore_patterns("*.json"))
    marker = 'cp "$BIN_PATH" "$MACOS_DIR/$EXECUTABLE"'
    replace(NATIVE / "scripts/bundle-app.sh", marker, marker + '\ncp -R ' + shlex.quote(str(media)) + ' "$RES_DIR/"')
    hardware(kit)
    geometry(kit)
    controls(kit)
    playback(kit)
    metal(kit)
    subprocess.run(["./bin/bk", "shaders"], cwd=NATIVE, check=True)
    print(NATIVE, flush=True)
    if target != "apple":
        args = ["--resource", media] if target == "ios" else []
        subprocess.run(["./bin/bk", "run", target, *args], cwd=NATIVE, check=True)
