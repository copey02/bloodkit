"""Stage Aperture without writing into the source packages."""
import importlib.util
from pathlib import Path
import shutil
import subprocess
import sys
import json
import math
from measure import ART

sys.dont_write_bytecode = True
HERE = Path(__file__).resolve().parent
BASE = HERE.parent / "glass-command-menu"
OUT = HERE.parents[1] / "build/glass-photo-inspector"


def load(path):
    spec = importlib.util.spec_from_file_location(path.stem, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module



c = load(BASE / "build.py")
c.OUT = OUT
c.ART = ART
c.SOURCE = OUT / "source"
replace = c.CLEAR["replace"]


def facts():
    lines = ["namespace chordkit", "fn photograph(index: u64) -> Photo {", "    let bins: Vec<f32> = Vec.new()"]
    for i, data in enumerate(json.loads((HERE / "measurements.json").read_text())):
        w, h, n = data["width"], data["height"], data["archived"]
        raw = w * h * 3
        assert all(sum(channel) == w * h for channel in data["bins"])
        peak = max(map(max, data["bins"]))
        if i < len(ART) - 1:
            lines.append(f"    if index == {i}u64 {{")
        for channel in data["bins"]:
            for value in channel:
                lines.append(f"        bins.push({math.sqrt(value / peak):.5f})")
        lines.append(f'        return Photo {{ key: "{data["name"]}", w: {w}.0, h: {h}.0, raw: "{raw:,} B", archive: "{n:,} B", savings: "{100*(1-n/raw):.1f}%", bins: move bins }}')
        if i < len(ART) - 1:
            lines.append("    }")
    return "\n".join(lines + ["}", ""])


def packages(dest):
    c.packages(dest)
    shutil.copytree(HERE / "core/src", dest / "core/src", dirs_exist_ok=True)
    (dest / "core/src/samples.blood").write_text(facts())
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
    variants = OUT / "variants"
    variants.mkdir(exist_ok=True)
    assets = []
    for photo in ART:
        for turn in range(4):
            for mono in ("", "Mono"):
                target = variants / f"{photo.stem}{turn}{mono}.jpg"
                assets.append(target)
                if not turn and not mono:
                    shutil.copy2(photo, target)
                else:
                    convert = ["-colorspace", "Gray"] if mono else []
                    subprocess.run(["magick", photo, "-rotate", str(turn * 90), *convert, "-quality", "96", target], check=True)
    a.stage(packages, "apple", assets)
    src = a.NATIVE / "vendor/bloodkit/src"
    replace(src / "panel_input.blood", "pub struct GlintPanel {",
            'pub struct GlintPanel {\n    pub photo: str = ""\n    pub mono: str = ""\n    pub image_box: contextmenu.Box = contextmenu.Box {}\n    pub crop: contextmenu.Box = contextmenu.Box {}\n    pub divider: f32 = 0.0')
    marker = "    let safe_top ="
    replace(src / "panel_surface.blood", marker, (HERE / "apple/photos.blood").read_text() + marker)
    replace(a.NATIVE / "bk.json", '"Chord"', '"Aperture"')
    replace(a.NATIVE / "bk.json", '"dev.bloodkit.chord"', '"dev.bloodkit.aperture"')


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
    c.print = lambda path: print(OUT / "Aperture.html" if path.name == "Chord.html" else path)
    c.bundle()
    for suffix in ("mjs", "css", "html"):
        (OUT / f"Chord.{suffix}").replace(OUT / f"Aperture.{suffix}")
    subprocess.run(["node", HERE / "tests/wasm.cjs"], check=True)
