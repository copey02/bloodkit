"""Build Gauge against read-only Halo sources, never in the original workspace."""
from importlib.util import module_from_spec, spec_from_file_location
from pathlib import Path
import argparse
import shutil

HERE = Path(__file__).resolve().parent
BASE = HERE.parent / "progress-gauge"
OUT = HERE.parents[1] / "build/glass-progress-gauge"
OVERLAY = OUT / "overlay"


def module(file):
    spec = spec_from_file_location(file.stem, file)
    result = module_from_spec(spec)
    spec.loader.exec_module(result)
    return result


halo = module(BASE / "build.py")
halo.OUT = OUT
halo.SOURCE = OUT / "source"


def run(*args):
    halo.run(*args, cwd=halo.SOURCE)


def patch(path, old, new):
    path.write_text(halo.CLEAR["swap"](path.read_text(), old, new))


def packages(dest):
    halo.packages(dest)
    for name in ("core", "example"):
        shutil.copytree(HERE / name, dest / name, dirs_exist_ok=True)
    source = dest / "example/src"
    demo = source / "demo.blood"
    patch(demo, '"Liquid"', '"Dial"')
    patch(demo, "    hero: halokit.Indicator\n", """    charts: Vec<halokit.Indicator> = Vec.new()
    weights: Vec<Glide> = Vec.new()
    push: Glide = Glide {}
    pushed: str = ""
    keyed: bool = false
    instant: bool = false
    aim: str = ""
    hush: str = ""
    tip: str = ""
    wait: f32 = 0.0
    warm: f32 = 0.0
    veil: Glide = Glide {}
    page: u64 = 0u64
    origin: f32 = 0.0
""")
    patch(demo, "    cursor: f32 = 0.0\n", "")
    patch(demo, '        hero: halokit.Indicator.new(halokit.Model { label: "Total" }),\n', "")
    patch(demo, "    t.refresh()\n    t\n}", "    t.setup()\n    t\n}")
    patch(demo, '    if id == "style" { return "style" }\n', """    if id == "style" { return "style" }
    if id == ":more" || id == ":back" { t.turn(id == ":more"); return id.clone() }
""")
    text = demo.read_text()
    a, b = text.index("fn Transfer.refresh("), text.index("fn Transfer.report(")
    demo.write_text(text[:a] + text[b:])
    patch(source / "layout.blood", "centered(back, ideal_w + dial_w + gap, h)",
          "centered(back, std.num.min(ideal_w + dial_w + gap, w - halokit.limit((w - 620.0) * 0.3, 0.0, 24.0)), h)")
    patch(source / "layout.blood", "    pub mini: bool = false\n", """    pub mini: bool = false
    /// The layout for the accessibility text sizes, in large.blood.
    pub large: bool = false
    /// The width of the gauge at the default text size.
    pub plain: f32 = 0.0
""")
    keys = source / "input.blood"
    patch(keys, "t.layout = layout(v)", "t.layout = arrange(v)")
    patch(keys, "    if p.w <= 0.0 { return }\n", "    if p.w <= 0.0 { return }\n    if l.large { t.reach(); return }\n")
    # A swipe turns the pages of large text.
    patch(keys, '    if t.held == "" { return "" }\n', """    if phase is .Down { t.origin = p.y }
    if phase is .Up && t.layout.large && (p.y - t.origin).abs() > 40.0 {
        let next = p.y < t.origin
        t.cancel()
        t.turn(next)
        return ""
    }
    if t.held == "" { return "" }
""")
    patch(keys, "if phase is .Hover { t.hover = over.clone(); return", "if phase is .Hover { t.hover = over.clone(); t.keyed = false; return")
    patch(keys, "        t.held = over.clone()\n    }\n", """        t.held = over.clone()
        t.pushed = over.clone()
        t.hush = over.clone()
        t.keyed = false
    }
""")
    # The highlight leaves a control together with the pointer.
    patch(keys, "    t.inside = over == t.held\n", """    t.inside = over == t.held
    if t.hover != "" { t.hover = over.clone() }
""")
    patch(keys, "        .Focus(key) => t.focus =", "        .Focus(key) => { t.keyed = true; t.focus =")
    patch(keys, '{ key.clone() } else { "" },', '{ key.clone() } else { "" } },')
    patch(keys, ".Key(key) => { t.cancel();", ".Key(key) => { t.cancel(); t.keyed = true; t.instant = true;")
    patch(source / "tests.blood",
          'liquid.lenses[0].kind == "gauge" && liquid.lenses[0].amount == halokit.liquid_height(t.amount)',
          'liquid.lenses[0].id == "window"')
    patch(source / "tests.blood", "orbit.lenses[1].start", 'lens(orbit, "orbit:0").start')
    # Short windows keep their two views at the normal text size. Large text has pages.
    patch(source / "tests.blood", "height: 255.0, scale: 1.6, touch", "height: 255.0, touch")
    meter = dest / "core/src/indicator.blood"
    patch(meter, "    phase: f32 = 0.0\n", "    phase: f32 = 0.0\n    sweep: Spring = Spring {}\n")
    patch(meter, "milestone }\n}", "milestone,\n        sweep: Spring { value: if sweeps { 1.0 } else { 0.0 } } }\n}")
    patch(meter, "    let springs: Vec<Spring> = Vec.new()\n    for", "    let sweeps = model.sweeps()\n    let springs: Vec<Spring> = Vec.new()\n    for")
    patch(meter, "    if changed { i.age = 0.0 }", """    if changed { i.age = 0.0 }
    if model.sweeps() && i.sweep.value == 0.0 { i.phase = 0.0 }""")
    patch(meter, "    let moving = false\n", """    let moving = i.sweep.follow(if i.model.sweeps() { 1.0 } else { 0.0 }, dt, response)
""")
    patch(meter, "pub fn Indicator.fraction(", """fn Model.sweeps(m: Model) -> bool { m.busy() || (m.kind == "spinner" && m.state == "paused") }

/// One while the work has no known length, and in between as it starts or stops.
pub fn Indicator.sweeping(i: Indicator) -> f32 { i.sweep.value }

/// Land on the requested value without travel.
pub fn Indicator.settle(mut i: Indicator) {
    for n in 0..i.springs.len() { i.springs[n] = Spring { value: i.model.at(n) } }
    i.sweep = Spring { value: if i.model.sweeps() { 1.0 } else { 0.0 } }
}

pub fn Indicator.fraction(""")
    frame = dest / "core/src/frame.blood"
    text = frame.read_text()
    a, b = text.index('    if m.busy() || (m.kind == "spinner"'), text.index("    let color = style.accent\n")
    frame.write_text(text[:a] + """    // The fill glides into the sweep and back out of it.
    let mix = i.sweep.value
    if mix > 0.0 {
        let beat = (i.phase * 6.2831853).sin()
        let sweep = 0.28 + 0.115 * beat
        let from = if kind == "bar" { (1.0 - sweep) * (0.5 - 0.5 * (i.phase * 6.2831853).cos()) } else { i.phase + 0.055 * beat }
        start = from * mix
        amount = amount * (1.0 - mix) + sweep * mix
        wave = wave * (1.0 - mix)
    }
""" + text[b:])


def stage(name):
    target = OVERLAY / name
    shutil.copytree(BASE / name, target, dirs_exist_ok=True)
    shutil.copytree(HERE / name, target, dirs_exist_ok=True)
    return target


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("target", choices=["test", "web", "apple"])
    target = parser.parse_args().target
    if target == "apple":
        apple = module(BASE / "apple/stage.py")
        apple.NATIVE = OUT / "native"
        apple.SRC = stage("apple")
        patch(apple.SRC / "surface.blood", "Color.hex(0x96D5FFu32, 1.0)", "Color.hex(mark.color, 1.0)")
        apple.stage(packages, target)
        manifest = apple.NATIVE / "bk.json"
        patch(manifest, '"dev.bloodkit.halo"', '"dev.bloodkit.gauge"')
        patch(manifest, '"Halo"', '"Gauge"')
        return
    packages(halo.SOURCE)
    # A seek with the keyboard lands at once.
    patch(halo.SOURCE / "wasm/src/main.blood", "            t.seek(x)\n", "            t.seek(x)\n            if y > 0.5 { t.jump() }\n")
    if target == "test":
        run("blood", "check", "--all-errors")
        run("blood", "lint")
        for name in ("core", "example"):
            run("blood", "test", name)
    run("blood", "build", "halo_web.open", "--target", "wasm32-unknown-unknown",
             "--emit", "cdylib", "--opt", "z", "-o", OUT / "halo.wasm")
    web = stage("web")
    # Names are drawn in the frame, so skip the browser's own. Only the keyboard shows a ring.
    patch(web / "progress.js", "        el.title=t.label;\n", "")
    patch(web / "progress.js", 'if(!settingFocus&&!blocked())send("focus",', 'if(!settingFocus&&!blocked()&&e.target.matches(":focus-visible"))send("focus",')
    # The software ring has no opacity of its own.
    patch(web / "surface.js", "        if(layer.key&&key", "        canvas.style.opacity=!gpu&&mode?opacity:1;\n        if(layer.key&&key")
    shutil.copytree(BASE / "glass", OVERLAY / "glass", dirs_exist_ok=True)
    halo.HERE = OVERLAY
    halo.bundle()
    if target == "test":
        sweep = OVERLAY / "wasm.cjs"
        sweep.write_text((BASE / "tests/wasm.cjs").read_text()
                         .replace("../../../build/progress-gauge/", "../")
                         .replace("../web/bridge.js", "./web/bridge.js"))
        patch(sweep, "function verify(view,f,standalone=false){", "function verify(view,f,standalone=false,paged=false){")
        patch(sweep, 'assert(ids.has("total")&&', 'assert((paged||ids.has("total"))&&')
        # Large text has pages. Every control must be on one of them.
        patch(sweep, "    const compact=frame(kit)", """    if(frame(kit).lenses.every(l=>l.id!=="modes")&&frame(kit).targets.every(t=>t.id!=="details")){
      for(const value of [0,.68,1]){
        kit.send("set","progress",value);
        while(kit.send("press",":back").action);
        const seen=new Set();
        for(;;){
          const f=frame(kit);f.targets.forEach(t=>seen.add(t.id));
          verify(view,f,false,true);
          if(!kit.send("press",":more").action)break;
        }
        for(const id of ["total","main","loss","finish","reset","style","channel0","channel1","channel2","view:0","view:1","view:2"])
          assert(seen.has(id),JSON.stringify({view,id}));
      }
      continue;
    }
    const compact=frame(kit)""")
        run("node", sweep)


if __name__ == "__main__":
    main()
