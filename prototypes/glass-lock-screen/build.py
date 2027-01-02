"""Stage Horizon without writing into the source packages."""
import importlib.util
from pathlib import Path
import shutil
import subprocess
import sys

sys.dont_write_bytecode = True
HERE = Path(__file__).resolve().parent
BASE = HERE.parent / "glass-command-menu"
OUT = HERE.parents[1] / "build/glass-lock-screen"


def load(path):
    spec = importlib.util.spec_from_file_location(path.stem, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


digits = load(HERE / "digits.py")
c = load(BASE / "build.py")
c.OUT = OUT
original = c.PANELS["renderer"]
c.PANELS["renderer"] = lambda web: digits.renderer(original, web)
c.ART = [HERE.parent / "glass-form-settings/art/Summit.jpg"]
c.SOURCE = OUT / "source"
replace = c.CLEAR["replace"]


def packages(dest):
    c.packages(dest)
    shutil.copytree(HERE / "core/src", dest / "core/src", dirs_exist_ok=True)
    style = dest / "glint/src/style.blood"
    replace(style, "pub struct Style {", "pub struct Style {\n    pub light: bool = false")
    replace(style, "width: limit(s.width", "light: s.light, width: limit(s.width")
    replace(style, "dark: true, opaque: solid", "dark: !v.light, opaque: solid")
    # Reserve the cell finish for the clock. Preserve sharp refracted detail
    # and a silver face even when the controls use the dark appearance.
    replace(style, "cell.blur = v.blur * 0.52", """cell.blur = v.blur * 0.22
        cell.dark_ink = true
        cell.saturation = 1.18
        cell.amount = 0.02 + v.tint * 0.72""")
    replace(style, "        cell.amount = 0.14 + v.tint * 0.43\n", "")
    if dest == c.SOURCE:
        shutil.copy2(HERE / "wasm/src/main.blood", dest / "wasm/src")


def native():
    a = load(BASE / "apple/stage.py")
    a.NATIVE = OUT / "native"
    a.SRC = OUT / "apple"
    for src in (BASE, HERE):
        shutil.copytree(src / "apple", a.SRC, dirs_exist_ok=True)
    a.stage(packages, "apple", c.ART)
    # The shader draws the photograph without its material. Describe Summit as the
    # dark picture it is, so the audit weighs white text over it in Light too.
    replace(a.NATIVE / "vendor/bloodkit/src/panel_surface.blood",
        "area, glass.plate, photo", "area, (glasscontrols.Style {}).finish(opaque).plate, photo")
    digits.native(a.NATIVE / "vendor/bloodkit/shaders/liquid_glass.metal", replace)
    subprocess.run(["./bin/bk", "shaders"], cwd=a.NATIVE, check=True)
    replace(a.NATIVE / "bk.json", '"Chord"', '"Horizon"')
    replace(a.NATIVE / "bk.json", '"dev.bloodkit.chord"', '"dev.bloodkit.horizon"')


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
    c.print = lambda path: print(OUT / "Horizon.html" if path.name == "Chord.html" else path)
    c.bundle()
    for suffix in ("mjs", "css", "html"):
        (OUT / f"Chord.{suffix}").replace(OUT / f"Horizon.{suffix}")
    subprocess.run(["node", HERE / "tests/wasm.cjs"], check=True)
