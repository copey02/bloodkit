"""Use Glint's optical and accessibility adapters in a generated Solstice app."""
from pathlib import Path
import runpy
import shlex
import shutil
import subprocess
import tempfile

SRC = Path(__file__).resolve().parent
HERE = SRC.parent
ROOT = HERE.parents[1]
NATIVE = ROOT / "build/glass-date-picker/native"
PANELS = runpy.run_path(str(HERE.parent / "glass-controls/apple/stage.py"))
replace = PANELS["replace"]


def keyboard(kit):
    PANELS["SHEET"]["hardware"](kit)
    path = kit / "ios/private/20_control_sync_and_events.inc"
    digits = [29, 18, 19, 20, 21, 23, 22, 26, 28, 25]
    cases = [(str(i), code) for i, code in enumerate(digits)]
    cases.extend([("PageUp", 116), ("PageDown", 121), ("DeleteOrBackspace", 51)])
    replace(path, "                case UIKeyboardHIDUsageKeyboardDeleteOrBackspace: code = 51; break;",
            "\n".join(f"                case UIKeyboardHIDUsageKeyboard{key}: code = {code}; break;"
                      for key, code in cases))
    src = kit / "src/panel_input.blood"
    marker = '        48u32 => if shift { "backtab" } else { "tab" },'
    numbers = "".join(f'        {code}u32 => "{i}",\n' for i, code in enumerate(digits))
    replace(src, marker, numbers + marker)


def stage(packages, target, panel_optics):
    packages(NATIVE)
    with tempfile.TemporaryDirectory(dir=NATIVE.parent) as folder:
        fresh = Path(folder) / "native"
        subprocess.run([ROOT / "bin/bk", "new", "Solstice", "dev.bloodkit.solstice", fresh],
                       cwd=ROOT, stdout=subprocess.DEVNULL, check=True)
        shutil.copytree(fresh, NATIVE, dirs_exist_ok=True)
    kit = NATIVE / "vendor/bloodkit"
    app = NATIVE / "solstice"
    for path in ("state.blood", "draw.blood", "tests.blood"):
        shutil.copy2(SRC / path, app / "src")
    replace(NATIVE / "workspace.blood", '"vendor/bloodkit"]', '"vendor/bloodkit", "contextmenu", "segments", "clearsegs", "slider", "glint", "datepick", "core"]')
    replace(app / "package.blood", ".Scheduler]", ".Scheduler, .Process]")
    deps = 'Dep { name: "contextmenu" }, Dep { name: "glasscontrols" }'
    replace(app / "package.blood", "deps: [", 'deps: [Dep { name: "solsticekit" }, Dep { name: "datepick" }, ' + deps + ",")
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
    keyboard(kit)
    PANELS["metal"](kit, panel_optics)
    # Neighboring dates can sit closer than one glyph height at large
    # type sizes. Give every label its own horizontal drawing bounds.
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
