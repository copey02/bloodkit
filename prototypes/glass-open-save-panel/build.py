"""Stage Scribe without writing into the source packages."""
import importlib.util
from pathlib import Path
import shutil
import subprocess
import sys

sys.dont_write_bytecode = True
HERE = Path(__file__).resolve().parent
BASE = HERE.parent / "glass-command-menu"
OUT = HERE.parents[1] / "build/glass-open-save-panel"


def load(path):
    spec = importlib.util.spec_from_file_location(path.stem, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module



c = load(BASE / "build.py")
c.OUT = OUT
c.ART += [HERE.parent / path for path in (
    "glass-inputs/art/River.jpg", "glass-inputs/art/Willow.jpg",
    "glass-form-settings/art/Summit.jpg", "glass-media-transport/art/BlueHour.jpg",
    "glass-controls/art/Drift.jpg", "glass-controls/art/Nettle.jpg", "glass-table/art/Trails.jpg")]
c.SOURCE = OUT / "source"
replace = c.CLEAR["replace"]


def packages(dest):
    c.packages(dest)
    shutil.copytree(HERE / "core/src", dest / "core/src", dirs_exist_ok=True)
    style = dest / "glint/src/style.blood"
    replace(style, "pub struct Style {", "pub struct Style {\n    pub light: bool = false")
    replace(style, "width: limit(s.width", "light: s.light, width: limit(s.width")
    replace(style, "dark: true, opaque: solid", "dark: !v.light, opaque: solid")
    if dest == c.SOURCE:
        shutil.copy2(HERE / "wasm/src/main.blood", dest / "wasm/src")


def native():
    a = load(BASE / "apple/stage.py")
    a.NATIVE = OUT / "native"
    a.SRC = OUT / "apple"
    for src in (BASE, HERE):
        shutil.copytree(src / "apple", a.SRC, dirs_exist_ok=True)
    field = a.SRC / "surface.blood"
    replace(field, '"Search commands…"', 't.label.clone()')
    replace(field, '    let wire = part.fields[0u64]\n', '')
    replace(field, 'let field = quillkit.Field', 'let wire = part.fields[if t.id == ":name" { 1u64 } else { 0u64 }]\n        let field = quillkit.Field')
    # The pill behind a field is drawn. Its text starts 12 points in, as in the browser. AppKit adds 2 of them itself.
    replace(field, "if !ctx.is_ios_platform { rect.x += 2.0; rect.w -= 4.0 }",
            "let pad: f32 = if ctx.is_ios_platform { 12.0 } else { 10.0 }\n        rect.x += pad\n        rect.w -= pad * 2.0")
    replace(field, 'kind: "search"', 'kind: if t.id == ":name" { "text" } else { "search" }')
    a.stage(packages, "apple", c.ART)
    src = a.NATIVE / "vendor/bloodkit/src"
    replace(src / "panel_input.blood", "pub struct GlintPanel {",
            'pub struct GlintPanel {\n    pub media: str = ""')
    # The fields follow the sheet, so Light gets dark text.
    surface = src / "panel_surface.blood"
    replace(surface, "wire: QuillWire, blocked: bool)", "wire: QuillWire, blocked: bool, light_sheet: bool)")
    replace(surface, "field, wire, part.blocked)", "field, wire, part.blocked, part.style.light)")
    replace(surface, "    ctx.is_light_mode = false\n    ctx.palette.text_primary = Color.white(1.0)\n    ctx.palette.text_tertiary = Color.white(0.76)\n    ctx.palette.accent = Color.white(1.0)",
            "    let tone = if light_sheet { Color.hex(0x142130u32, 1.0) } else { Color.white(1.0) }\n    ctx.is_light_mode = light_sheet\n    ctx.palette.text_primary = tone\n    ctx.palette.text_tertiary = Color { r: tone.r, g: tone.g, b: tone.b, a: 0.76 }\n    ctx.palette.accent = tone")
    marker = "    chord_field(mut rt, mut ctx, win, cr, part)"
    replace(src / "panel_surface.blood", marker, (HERE / "apple/photos.blood").read_text() + marker)
    replace(a.NATIVE / "bk.json", '"Chord"', '"Scribe"')
    replace(a.NATIVE / "bk.json", '"dev.bloodkit.chord"', '"dev.bloodkit.scribe"')


if __name__ == "__main__":
    target = sys.argv[1]
    if target == "apple":
        native()
        sys.exit()
    packages(c.SOURCE)
    def blood(*args):
        subprocess.run(["blood", *args], cwd=c.SOURCE, check=True)
    blood("check", "--all-errors")
    if target == "check":
        sys.exit()
    blood("lint")
    blood("test", "core")
    blood("build", "chord_web.open", "--target", "wasm32-unknown-unknown", "--emit",
          "cdylib", "--opt", "z", "-o", OUT / "chord.wasm")
    c.HERE = HERE
    c.print = lambda path: print(OUT / "Scribe.html" if path.name == "Chord.html" else path)
    c.bundle()
    for suffix in ("mjs", "css", "html"):
        (OUT / f"Chord.{suffix}").replace(OUT / f"Scribe.{suffix}")
    subprocess.run(["node", HERE / "tests/wasm.cjs"], check=True)
