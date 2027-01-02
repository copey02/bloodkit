"""Stage Vantage without writing into the source packages."""
import importlib.util
from pathlib import Path
import shutil
import subprocess
import sys

sys.dont_write_bytecode = True
HERE = Path(__file__).resolve().parent
BASE = HERE.parent / "glass-command-menu"
OUT = HERE.parents[1] / "build/glass-mission-control"


def load(path):
    spec = importlib.util.spec_from_file_location(path.stem, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


c = load(BASE / "build.py")
c.OUT = OUT
c.ART = [HERE.parent / path for path in (
    "sidebar-inspector/art/Stillwater.jpg", "sidebar-inspector/art/Tide.jpg",
    "sidebar-inspector/art/Switchback.jpg", "media-transport/art/Pacific.jpg",
    "glass-date-picker/art/Coast.jpg", "glass-split-inspector/art/Beacon.jpg")]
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
    surface = src / "panel_surface.blood"
    marker = "    chord_field(mut rt, mut ctx, win, cr, part)"
    replace(surface, marker, (HERE / "apple/photos.blood").read_text() + marker)
    # Photographs draw after everything else in their layer. Ink marked with
    # a plus goes one layer higher, so it can sit on a photograph.
    text = surface.read_text()
    start = text.index("priv fn panel_ink(")
    end = text.index("priv fn ui_draw_panel(", start)
    ink = text[start:end].replace("LAYER_GLASS_CHROME", "layer")
    ink = ink.replace("mark: glasscontrols.Ink)", "mark: glasscontrols.Ink, kind: str, layer: u32)")
    ink = ink.replace("mark.kind", "kind")
    ink = ink.replace('    } else if kind == "focus" {', '''    } else if kind == "ring" {
        ctx_add_rect(mut ctx, layer, r, Color.clear(), mark.size, mark.weight.to_f32(), ink)
    } else if kind == "focus" {''')
    # App icons are larger than a button's symbol, so their clip grows too.
    clip = "Rect.new(rect_center_x(r) - 22.0, rect_center_y(r) - 22.0, 44.0, 44.0)"
    assert ink.count(clip) == 1
    ink = ink.replace(clip, "Rect.new(rect_center_x(r) - std.num.max(22.0f32, mark.size), rect_center_y(r) - std.num.max(22.0f32, mark.size), std.num.max(44.0f32, mark.size * 2.0), std.num.max(44.0f32, mark.size * 2.0))")
    surface.write_text(text[:start] + ink + text[end:])
    replace(surface, "{ panel_ink(mut ctx, panel_bounds(cr, mark.box), mark) }", '''{
        let high = mark.kind.starts_with("+")
        panel_ink(mut ctx, panel_bounds(cr, mark.box), mark, if high { mark.kind[1u64..mark.kind.len()] } else { mark.kind },
            if high { LAYER_PROMOTED_CARD } else { LAYER_GLASS_CHROME })
    }''')
    replace(a.NATIVE / "bk.json", '"Chord"', '"Vantage"')
    # dev.bloodkit.vantage belongs to the sidebar-inspector prototype.
    replace(a.NATIVE / "bk.json", '"dev.bloodkit.chord"', '"dev.bloodkit.vantage-spaces"')


def painter(path):
    """Draw photographs, rings and raised ink in order on the web canvas."""
    swap = c.CLEAR["swap"]
    text = path.read_text()
    text = swap(text, "function sidebarInk(canvas,symbols){", "function sidebarInk(canvas,symbols,picture){")
    text = swap(text, "    for(const item of frame.ink){\n      const b=sidebarBox(item.box,view);", '''    for(const mark of frame.ink){
      const item=mark.kind[0]==="+"?{...mark,kind:mark.kind.slice(1)}:mark;
      const b=sidebarBox(item.box,view);
      if(item.kind==="picture"){picture?.(g,item,b);continue}''')
    text = swap(text, '        if(item.kind==="focus"){', '''        if(item.kind==="ring"){
          const t=item.weight/2;
          g.beginPath();g.roundRect(b.x+t,b.y+t,b.w-2*t,b.h-2*t,Math.max(0,item.size-t));
          g.lineWidth=item.weight;g.stroke();
        }else if(item.kind==="focus"){''')
    path.write_text(text)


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
    c.print = lambda path: print(OUT / "Vantage.html" if path.name == "Chord.html" else path)
    c.bundle()
    painter(OUT / "Chord.mjs")
    for name in ("Chord", "Inline"):
        painter(OUT / f"{name}.html")
    for suffix in ("mjs", "css", "html"):
        (OUT / f"Chord.{suffix}").replace(OUT / f"Vantage.{suffix}")
    subprocess.run(["node", HERE / "tests/wasm.cjs"], check=True)
