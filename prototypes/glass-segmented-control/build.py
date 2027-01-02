"""Layer the workbench over a disposable copy of the two Prism prototypes."""
from importlib.util import module_from_spec, spec_from_file_location
from pathlib import Path
from base64 import b64encode
import argparse
import shutil
import subprocess
import sys

sys.dont_write_bytecode = True
HERE = Path(__file__).resolve().parent
BASE = HERE.parent / "segmented-control"
OUT = HERE.parents[1] / "build/glass-segmented-control"
COPY = OUT / "overlay"


def prepare():
    spec = spec_from_file_location("clear", BASE / "build.py")
    clear = module_from_spec(spec)
    spec.loader.exec_module(clear)
    clear.HERE, clear.OUT = COPY, OUT
    clear.SOURCE, clear.NATIVE = OUT / "source", OUT / "native"

    def run(*args, cwd=clear.SOURCE):
        subprocess.run(args, cwd=cwd, check=True)

    clear.run = run
    for folder in ("core", "wasm", "glass", "apple", "web", "tests"):
        shutil.copytree(BASE / folder, COPY / folder, dirs_exist_ok=True)
        if (HERE / folder).exists():
            shutil.copytree(HERE / folder, COPY / folder, dirs_exist_ok=True)
    shutil.copy2(BASE / "workspace.blood.in", COPY)
    for path in ("popover/web/style.css", "color-picker/apple/input.blood"):
        (OUT / path).parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(HERE.parent / path, OUT / path)
    clear.replace(COPY / "tests/wasm.cjs", "../../build/segmented-control/prism.wasm", "../prism.wasm")
    with open(COPY / "web/control.css", "a") as css:
        css.write((HERE / "web/states.css").read_text())
    # The glass chooses the ink. Hover highlights need to know which one.
    clear.replace(COPY / "web/surface.js", "      const backend=ready?",
                  "      rail.dataset.ink=finish.track.dark_ink?\"dark\":\"light\";\n      const backend=ready?")
    clear.replace(COPY / "apple/input.blood", "pub struct PrismRail {", "pub struct PrismRail {\n    pub keys: Vec<str> = Vec.new()")
    clear.replace(COPY / "apple/input.blood", "cv.prisms.push(PrismRail { ", "cv.prisms.push(PrismRail { keys: move keys, ")
    clear.replace(COPY / "apple/surface.blood", "    if part.frame.active { ui_prism_surface(", """    // The segment under the pointer brightens below the lens.
    for i in 0..part.keys.len() {
        if ctx.hovered_id != part.keys[i] || part.items[i].disabled || part.frame.held { continue }
        let h = part.frame.layout.hit(i.to_u32())
        let rail = part.frame.layout.rail
        let x = rail.pad + rail.slot * i.to_f32()
        ctx_add_rect(mut ctx, LAYER_GLASS_CHROME, Rect.new(r.x + x, r.y + rail.pad, rail.slot, h.h - 2.0 * rail.pad),
            Color.hex(if g.track.dark_ink { 0x080B10u32 } else { 0xF7F4EFu32 }, 0.09), (h.h - 2.0 * rail.pad) * 0.5, 0.0, Color.clear())
    }
    if part.frame.active { ui_prism_surface(""")
    # At rest the lens covers one whole segment, so its ink needs no ray to find the edge.
    clear.replace(COPY / "apple/surface.blood", "    for i in 0..part.items.len() {\n        let item = part.items[i]", """    let turn = dark
    let ray = tag
    for i in 0..part.items.len() {
        let item = part.items[i]
        let first = ctx.glyph_layers[slot].len()
        let rest = part.frame.active && !part.frame.held && !part.frame.lens.moving && part.frame.choice == i.to_u32()
        let dark = if rest { !turn } else { turn }
        let tag = if rest { id_xform() } else { ray }""")
    clear.replace(COPY / "apple/surface.blood", "    }\n    for i in before..ctx.glyph_layers[slot].len() { ctx.glyph_layers[slot][i].xform = tag }", """        for j in first..ctx.glyph_layers[slot].len() { ctx.glyph_layers[slot][j].xform = tag }
    }""")
    clear.replace(COPY / "apple/surface.blood", "    let before = ctx.glyph_layers[slot].len()\n", "")
    # A disabled segment stays dimmer than its neighbors and still reads.
    clear.replace(COPY / "apple/surface.blood", "0.46f32", "0.68f32")
    clear.replace(COPY / "web/mask.js", ".46 : 1", ".68 : 1")
    clear.replace(COPY / "web/bridge.js", "    const model={", """    const model={
      toggle:(mask,i)=>api.prism_toggle(index(mask),index(i)),
      total:mask=>api.prism_total(index(mask)),""")
    return clear


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("target", choices=["apple", "web", "test"])
    target = parser.parse_args().target
    clear = prepare()
    if target == "apple":
        # Add the two optional treatments before the staging helper compiles Metal.
        original_metal = clear.metal

        def metal(shader, src):
            clear.replace(shader, "c = in.params4.z < -1.5 ?", """if (in.params4.z < -3.5) c *= float3(0.76, 0.96, 1.18);
            else if (in.params4.z < -2.5) c *= float3(1.19, 1.02, 0.74);
            else c = in.params4.z < -1.5 ?""")
            original_metal(shader, src)

        clear.metal = metal
        clear.apple()
        # Shadows fade out by 32 points. Keep the lens's quad off the middle of its neighbors.
        clear.replace(clear.NATIVE / "vendor/bloodkit/src/prism_surface.blood",
                      "    let rect = Rect.new(r.x - 42.0, r.y + r.h * 0.5 - 88.0, r.w + 84.0, 176.0)",
                      "    let room = std.num.min(33.0f32, r.w * 0.45)\n    let rect = Rect.new(r.x - room, r.y + r.h * 0.5 - 88.0, r.w + 2.0 * room, 176.0)")
        clear.replace(clear.NATIVE / "bk.json", '"dev.bloodkit.prismclear"', '"dev.bloodkit.prismworkbench"')
        clear.replace(clear.NATIVE / "bk.json", '"Prism Clear"', '"Prism"')
        return
    clear.stage()
    if target == "test":
        clear.run("blood", "check", "--all-errors")
        clear.run("blood", "lint")
        for package in ("prism", "core"):
            clear.run("blood", "test", package)
    dawn = HERE.parent / "progress-gauge/art/Daybreak.jpg"
    clear.replace(COPY / "web/demo.js", "DAYBREAK", b64encode(dawn.read_bytes()).decode("ascii"))
    clear.web()
    if target == "test":
        clear.run("node", COPY / "tests/wasm.cjs", OUT / "copied-style.txt")
        clear.compat()


if __name__ == "__main__":
    main()
