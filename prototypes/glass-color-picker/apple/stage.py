"""Use Glint's optical and accessibility adapters in a generated Opal app."""
from pathlib import Path
import runpy
import shlex
import shutil
import subprocess
import tempfile

SRC = Path(__file__).resolve().parent
HERE = SRC.parent
ROOT = HERE.parents[1]
NATIVE = ROOT / "build/glass-color-picker/native"
PANELS = runpy.run_path(str(HERE.parent / "glass-controls/apple/stage.py"))
replace = PANELS["replace"]


IRIS = HERE.parent / "color-picker/apple"
QUILL = HERE.parent / "glass-inputs/apple"
excerpt = PANELS["excerpt"]


def editors(kit):
    # Let the stock single-line editor own its selection, IME and native
    # undo stack. Quill installs its delegate on this generated host only.
    PANELS["SHEET"]["hardware"](kit)
    runpy.run_path(str(QUILL / "stage.py"))["editors"](kit)
    # Route typing and color history to separate managers, even when only
    # the window has a pending redo. Leave non-docked controls untouched.
    mac = kit / "mac/appkit"
    marker = "@interface BKMacHostedSecureField : NSSecureTextField"
    replace(mac / "hosted_views.inc", marker, (SRC / "editor.inc").read_text() + "\n" + marker)
    text = mac / "canvas/text.inc"
    replace(text, "BKMacHostedTextField *htf = [[BKMacHostedTextField alloc] initWithFrame:box];",
            """BKMacHostedTextField *htf;
                if (f->flags & BK_NTF_DOCKED) {
                    BKOpalField *field = [[BKOpalField alloc] initWithFrame:box];
                    entry.typing = [NSUndoManager new];
                    field.opalTyping = entry.typing;
                    htf = field;
                } else htf = [[BKMacHostedTextField alloc] initWithFrame:box];""")
    marker = "    BOOL ours = NO;"
    replace(text, marker, """    if ([r isKindOfClass:NSTextView.class] &&
        [((NSTextView *)r).delegate isKindOfClass:BKOpalField.class]) return r.undoManager;
""" + marker)
    source = kit / "src"
    path = source / "panel_input.blood"
    native = (QUILL / "input.blood").read_text()
    wire = excerpt(native, "@derive(Eq)\npub struct QuillWire", "@derive(Eq)\npub struct QuillPanel")
    field = excerpt(native, "pub fn Page.quill_field", "pub fn CanvasScope.panel_photo")
    with path.open("a") as output:
        output.write("\n" + wire + field)
    marker = "    pub frame: glasscontrols.Frame"
    replace(path, marker, marker + """
    pub fields: Vec<QuillWire>
    pub sample: colorpicker.Sample
    pub ramps: Vec<opalkit.Ramp>""")
    replace(path, "    pub origin: Point", "    pub origin: Point\n    pub keyboard: f32")
    replace(path, "origin: app.inputs.panel_origin", "origin: app.inputs.panel_origin, keyboard: app.inputs.keyboard_h")
    replace(path, "    if !env.unfolded", """    if env.touch && env.keyboard > 0.0 {
        v.height = std.num.min(height, std.num.max(54.0f32, env.screen.y - env.origin.y - env.keyboard - 5.0))
    }
    if !env.unfolded""")
    replace(path, "        48u32 => if shift", '        51u32 => "delete",\n        48u32 => if shift')
    replace(path, "            let b = t.box", """            if t.role == "textbox" { continue }
            let b = t.box""")
    marker = "    panel_area: Rect = Rect.zero()"
    replace(source / "ui_runtime.blood", marker, marker + "\n    opal_editor: u32 = 0u32\n    opal_history: bool = false")
    marker = "    if ev.kind == EV_FOCUS_CHANGED && ev.a == 0u32 {"
    replace(path, marker, """    if !rt.panel_blocked && ev.kind == EV_NATIVE_TEXT_FOCUSED && ev.a == rt.opal_editor {
        inp.panel_events.push(.Focus(if ev.b != 0u32 { "value" } else { "" }))
        return false
    }
""" + marker)
    replace(source / "ui_runtime_canvas.blood", "ui_draw_panel(mut rt, mut ctx, cr, part)",
            "ui_draw_panel(mut rt, mut ctx, win, cr, part)")


def surfaces(kit, spectrum):
    shader = kit / "shaders/liquid_glass.metal"
    iris = (IRIS / "spectrum.metal").read_text().split("// The chip")[0]
    marker = "fragment float4 uiSurfaceFragment("
    replace(shader, marker, spectrum + "\n" + iris + marker)
    marker = "    float mode = in.params0.z;"
    replace(shader, marker, marker + "\n    if (mode == 11.0) return irisSurface(in);")
    ink = kit / "src/panel_surface.blood"
    source = (IRIS / "surface.blood").read_text().split("priv fn iris_chip")[0]
    editor = (QUILL / "surface.blood").read_text().split("priv fn ui_draw_panel")[0]
    editor = editor.replace("_ => RET_NEXT", "_ => RET_DONE")
    editor = editor.replace('field.kind == "tokens" || field.kind == "search"', "true")
    with ink.open("a") as output:
        output.write("\n" + source + editor + (SRC / "surface.blood").read_text())
    replace(ink, "mut ctx: RenderContext, cr: Rect, part: GlintPanel",
            "mut ctx: RenderContext, win: u64, cr: Rect, part: GlintPanel")
    marker = "    for mark in f.ink.view_of()"
    replace(ink, marker, """    for r in part.ramps.view_of() { opal_ramp(mut ctx, cr, r, part.sample) }
""" + marker)
    marker = "    ctx_pop_decorative(mut ctx)"
    replace(ink, marker, marker + "\n    opal_field(mut rt, mut ctx, win, cr, part)")


def stage(packages, target, panel_optics, spectrum):
    packages(NATIVE)
    with tempfile.TemporaryDirectory(dir=NATIVE.parent) as folder:
        fresh = Path(folder) / "native"
        subprocess.run([ROOT / "bin/bk", "new", "Opal", "dev.bloodkit.opal", fresh],
                       cwd=ROOT, stdout=subprocess.DEVNULL, check=True)
        shutil.copytree(fresh, NATIVE, dirs_exist_ok=True)
    kit = NATIVE / "vendor/bloodkit"
    app = NATIVE / "opal"
    for path in ("state.blood", "draw.blood", "tests.blood"):
        shutil.copy2(SRC / path, app / "src")
    replace(NATIVE / "workspace.blood", '"vendor/bloodkit"]', '"vendor/bloodkit", "contextmenu", "segments", "clearsegs", "slider", "glint", "iris", "quill", "core"]')
    replace(app / "package.blood", ".Scheduler]", ".Scheduler, .Process]")
    deps = 'Dep { name: "opalkit" }, Dep { name: "colorpicker" }, Dep { name: "quillkit" }, Dep { name: "contextmenu" }, Dep { name: "glasscontrols" }'
    replace(app / "package.blood", "deps: [", 'deps: [' + deps + ",")
    replace(kit / "package.blood", 'name: "bloodkit"', 'name: "bloodkit"\n    deps: [' + deps + ']')
    marker = "std.sys.SystemEnv } {$" + "{WORK_START}"
    replace(NATIVE / "scripts/gen-entry.sh", marker, marker.replace("SystemEnv", "SystemEnv, std.sys.SystemProcess"), expected=2)
    replace(NATIVE / "scripts/audit.sh", "bloodkit.BkDbHost, std.sys.SystemEnv } {",
            "bloodkit.BkDbHost, std.sys.SystemEnv, std.sys.SystemProcess } {")
    media = NATIVE / "media"
    media.mkdir(exist_ok=True)
    for image in sorted((HERE / "art").glob("*.jpg")):
        shutil.copy2(image, media)
    marker = 'cp "$BIN_PATH" "$MACOS_DIR/$EXECUTABLE"'
    replace(NATIVE / "scripts/bundle-app.sh", marker, marker + '\ncp -R ' + shlex.quote(str(media)) + ' "$RES_DIR/"')
    PANELS["geometry"](kit)
    PANELS["controls"](kit)
    editors(kit)
    PANELS["metal"](kit, panel_optics)
    surfaces(kit, spectrum)
    # Keep neighboring labels separate under increased text size.
    ink = kit / "src/panel_surface.blood"
    replace(ink, '        let m = ctx_measure_text(mut ctx, mark.text,',
            '        ctx_push_clip(mut ctx, Rect.new(r.x, r.y - 6.0, r.w, r.h + 12.0))\n'
            '        let m = ctx_measure_text(mut ctx, mark.text,')
    replace(ink, '            r.w, mark.size, mark.weight, false, ink, VIBRANCY_NONE)',
            '            r.w, mark.size, mark.weight, false, ink, VIBRANCY_NONE)\n        ctx_pop_clip(mut ctx)')
    subprocess.run(["./bin/bk", "shaders"], cwd=NATIVE, check=True)
    print(NATIVE, flush=True)
    if target != "apple":
        args = ["--resource", media] if target == "ios" else []
        subprocess.run(["./bin/bk", "run", target, *args], cwd=NATIVE, check=True)
