#!/usr/bin/env python3
"""Stage the Opal prototype without changing BloodKit or its toolchain."""
from base64 import b64encode
from pathlib import Path
import argparse
import json
import runpy
import shutil
import subprocess

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
OUT = ROOT / "build/glass-color-picker"
SOURCE = OUT / "source"
GLINT = HERE.parent / "glass-controls"
PANELS = runpy.run_path(str(GLINT / "build.py"))
CLEAR = runpy.run_path(str(HERE.parent / "segmented-control/build.py"))
ART = HERE / "art"
IRIS = HERE.parent / "color-picker"


def run(*args, cwd=SOURCE):
    subprocess.run(args, cwd=cwd, check=True)


def packages(folder):
    marker = folder / ".opal"
    if folder.is_symlink() or (folder.exists() and not marker.is_file()):
        raise RuntimeError(f"Refusing to overwrite a different project in {folder}")
    folder.mkdir(parents=True, exist_ok=True)
    marker.touch()
    sources = {"contextmenu": HERE.parent / "context-menu/core", "slider": HERE.parent / "slider/core",
               "segments": HERE.parent / "segments/core", "clearsegs": HERE.parent / "segmented-control/core",
               "glint": GLINT / "core", "iris": HERE.parent / "color-picker/core",
               "core": HERE / "core"}
    if folder == SOURCE:
        sources["wasm"] = HERE / "wasm"
        shutil.copy2(HERE / "workspace.blood.in", folder / "workspace.blood")
    else:
        sources["quill"] = HERE.parent / "glass-inputs/core"
    for name, source in sources.items():
        dest = folder / name
        if dest.exists():
            shutil.rmtree(dest)
        shutil.copytree(source, dest, ignore=shutil.ignore_patterns(".blood", "target", "build"))


def b64(file):
    return b64encode(file.read_bytes()).decode("ascii")


def spectrum(metal=False):
    """Extend the existing Iris sampler. Each back end uses the same ray and rim."""
    swap = CLEAR["swap"]
    if metal:
        ramp = runpy.run_path(str(IRIS / "build.py"))["spectrum"](True)
    else:
        ramp = (IRIS / "glass/spectrum.wgsl").read_text()
    markers = """    if (box.w > 5.5) {
        let square = fract(0.5 * (floor(p.x*0.2) + floor(p.y*0.2)));
        return mix(vec3f(0.74 + square*0.49), hsv.xyz, hsv.w);
    }
    if (box.w > 4.5) { return vec3f(ink.x,ink.y,uv.x); }
    if (box.w > 3.5) { return vec3f(ink.x,uv.x,ink.z); }
    if (box.w > 2.5) { return vec3f(uv.x,ink.y,ink.z); }
"""
    if metal:
        markers = markers.replace("vec3f", "float3").replace("let ", "auto ")
    marker = "    auto tile =" if metal else "    let tile ="
    ramp = swap(ramp, marker, markers + marker)
    return swap(ramp, "if (dist > 14.0)", "if (lens.z <= 0.0 || dist > 14.0)")


def software():
    swap = CLEAR["swap"]
    source = (IRIS / "web/spectrum.js").read_text()
    source = source[source.index("function canvasSpectrum"):source.index("  paint(f.hue")]
    source = swap(source, "corner,x,y,R,zoom) {", "corner,x,y,R,zoom,rgba) {")
    source = swap(source, '    } else {\n      ctx.fillStyle="#fbfbfb";', """    } else if(kind>=3&&kind<=5){
      for(const end of [0,1]){
        const values=ink.map((v,i)=>Math.round(255*(i===kind-3?end:v)));
        gradient.addColorStop(end,"rgb("+values.join(" ")+")");
      }
    } else {
      ctx.fillStyle="#fbfbfb";""")
    source = swap(source, "      const rgb=ink.map", """      if(kind===6){
        ctx.fillStyle="rgb("+[rgba>>>24,rgba>>>16&255,rgba>>>8&255].join(" ")+" / "+(rgba&255)/255+")";
        ctx.fillRect(0,0,w,h);ctx.restore();ctx.restore();return;
      }
      const rgb=ink.map""")
    source = swap(source, "      if (kind===1) return hue(u,i);", """      if (kind===1) return hue(u,i);
      if (kind>=3) return kind-3===i?u:ink[i];""")
    return source + "  for(const r of f.ramps)paint(r.box,r.kind,r.corner,r.x,r.y,r.radius,r.zoom,r.rgba);\n}\n"


def renderer():
    swap = CLEAR["swap"]
    web = HERE / "web"
    code = PANELS["renderer"](GLINT / "web")
    code = swap(code, "    async upload(image) {",
                "    ramps:await opalPipeline(device,format),\n    async upload(image) {")
    shader = spectrum() + (web / "ramps.wgsl").read_text()
    return code + "\nconst opalShader=" + json.dumps(shader) + ";\n" + (web / "ramps.js").read_text() + "\n" + software()


def surfaces():
    swap = CLEAR["swap"]
    code = (GLINT / "web/surface.js").read_text()
    code = swap(code, "  const cpu=canvasGlass()", "  const ramps=colorLayer(node);\n  const cpu=canvasGlass()")
    return swap(code, "        for(const item of f.lenses){",
                "        ramps(gpu,f,view,scale);\n        for(const item of f.lenses){")


def bundle():
    web = HERE / "web"
    swap = CLEAR["swap"]
    wasm = b64(OUT / "opal.wasm")
    code = f'const bytes=Uint8Array.from(atob("{wasm}"),c=>c.charCodeAt(0));\n'
    code += renderer()
    ink = (PANELS["VANTAGE"] / "web/ink.js").read_text()
    ink = swap(ink, '    let text=item.text;', '    g.beginPath();g.rect(b.x,b.y-6,b.w,b.h+12);g.clip();\n    let text=item.text;')
    code += swap(ink, "'-apple-system,BlinkMacSystemFont,", "'-apple-system,BlinkMacSystemFont,system-ui,")
    code += (GLINT / "web/drop.js").read_text() + "\n"
    code += surfaces()
    for name in ("bridge", "picker"):
        code += (web / f"{name}.js").read_text() + "\n"
    code += "const createOpal=opalEngine(bytes);\n"
    css = (GLINT / "web/controls.css").read_text() + (web / "picker.css").read_text()
    (OUT / "Opal.mjs").write_text(code + "export { createOpal, mountOpal };\n")
    (OUT / "Opal.css").write_text(css)
    page = (web / "index.html").read_text()
    page = swap(page, "/*STYLE*/", (web / "demo.css").read_text() + css)
    demo = 'const pond="data:image/jpeg;base64,' + b64(ART / "Pond.jpg") + '";\n'
    page = swap(page, "/*SCRIPT*/", code + demo + (web / "demo.js").read_text())
    for name, height in (("Opal.html", "100dvh"), ("Inline.html", "556px")):
        output = swap(page, "HOST_HEIGHT", height)
        (OUT / name).write_text(output)
        print(OUT / name)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("target", choices=["test", "stage", "wasm", "web", "apple", "mac", "ios"])
    target = parser.parse_args().target
    if target in ("apple", "mac", "ios"):
        runpy.run_path(str(HERE / "apple/stage.py"))["stage"](packages, target, PANELS["panel_optics"], spectrum(True))
        return
    packages(SOURCE)
    if target == "stage":
        return
    if target == "test":
        run("blood", "check", "--all-errors")
        run("blood", "lint")
        run("blood", "test", "core")
        run("blood", "test", "iris")
    run("blood", "build", "opal_web.open", "--target", "wasm32-unknown-unknown",
        "--emit", "cdylib", "--opt", "z", "-o", OUT / "opal.wasm")
    if target != "wasm":
        bundle()
    if target == "test":
        run("node", HERE / "tests/wasm.cjs", cwd=ROOT)


if __name__ == "__main__":
    main()
