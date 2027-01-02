"""Stage Relay without writing into the source packages."""
import importlib.util
from pathlib import Path
import shutil
import subprocess
import sys

sys.dont_write_bytecode = True
HERE = Path(__file__).resolve().parent
BASE = HERE.parent / "glass-command-menu"
OUT = HERE.parents[1] / "build/glass-share-sheet"


def load(path):
    spec = importlib.util.spec_from_file_location(path.stem, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module



c = load(BASE / "build.py")
c.OUT = OUT
c.ART = [HERE.parent / "sidebar-inspector/art/Tide.jpg"]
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
    a.stage(packages, "apple", c.ART)
    src = a.NATIVE / "vendor/bloodkit/src"
    replace(src / "panel_input.blood", "pub struct GlintPanel {",
            'pub struct GlintPanel {\n    pub media: str = ""')
    marker = "    chord_field(mut rt, mut ctx, win, cr, part)"
    # A symbol grows with the text, and so does the room it is drawn in.
    replace(src / "panel_surface.blood", "rect_center_x(r) - 22.0, rect_center_y(r) - 22.0, 44.0, 44.0)",
            "rect_center_x(r) - std.num.max(22.0f32, mark.size * 0.8), rect_center_y(r) - std.num.max(22.0f32, mark.size * 0.8), "
            "std.num.max(44.0f32, mark.size * 1.6), std.num.max(44.0f32, mark.size * 1.6))")
    replace(src / "panel_surface.blood", marker, (HERE / "apple/photos.blood").read_text() + marker)
    replace(a.NATIVE / "bk.json", '"Chord"', '"Relay"')
    replace(a.NATIVE / "bk.json", '"dev.bloodkit.chord"', '"dev.bloodkit.relay"')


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
    c.print = lambda path: print(OUT / "Relay.html" if path.name == "Chord.html" else path)
    c.bundle()
    for suffix in ("mjs", "css", "html"):
        (OUT / f"Chord.{suffix}").replace(OUT / f"Relay.{suffix}")
    subprocess.run(["node", HERE / "tests/wasm.cjs"], check=True)
