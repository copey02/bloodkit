#!/usr/bin/env python3
"""Build Cadence Mini in a private workspace alongside its Cadence dependencies."""
import argparse
from base64 import b64encode
import json
from pathlib import Path
import runpy
import shutil
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
OUT = ROOT / "build/glass-media-transport"
SOURCE = OUT / "source"
NATIVE = OUT / "native"
CADENCE = HERE.parent / "media-transport"
RELAY = HERE.parent / "toast"
CLEAR = runpy.run_path(str(HERE.parent / "segmented-control/build.py"))
swap = CLEAR["swap"]
ART = CADENCE / "art"


def run(*args, cwd=SOURCE):
    subprocess.run(args, cwd=cwd, check=True)


def packages(folder):
    marker = folder / ".cadence-mini"
    if folder.is_symlink() or (folder.exists() and not marker.is_file()):
        raise RuntimeError(f"Refusing to overwrite a different project in {folder}")
    folder.mkdir(parents=True, exist_ok=True)
    marker.touch()
    sources = {"contextmenu": HERE.parent / "context-menu/core", "transport": CADENCE / "core",
               "core": HERE / "core"}
    if folder == SOURCE:
        sources["wasm"] = HERE / "wasm"
        shutil.copy2(HERE / "workspace.blood.in", folder / "workspace.blood")
    for name, source in sources.items():
        destination = folder / name
        if destination.exists():
            shutil.rmtree(destination)
        shutil.copytree(source, destination, ignore=shutil.ignore_patterns(".blood", "target", "build"))


def b64(file):
    return b64encode(file.read_bytes()).decode("ascii")


def adapter(web):
    """Keep Cadence's resource lifetime, upload, readback and fallback paths."""
    base = CADENCE / "web"
    bridge = swap((base / "bridge.js").read_text(), "width=742", "width=468")
    bridge = swap(bridge, "      send(kind", """      pull(phase,y,seconds){
        return read(api.deck_pull(handle,phase,y,seconds));
      },
      send(kind""")
    surface = (base / "surface.js").read_text()
    old = CLEAR["excerpt"](surface, "        if(bar.w){", "        for(const [id,layer]")
    surface = swap(surface, old, "        if(bar.w)miniLenses(f,lens,plate,button);\n")
    surface = swap(surface, "g=plate,pull=0", "g=plate,pull=0,opacity=1")
    surface = swap(surface, "canvas.hidden=false;", "canvas.hidden=false; canvas.style.opacity=opacity;")
    common = (base / "ink.js").read_text().split("  return function paint(")[0]
    common += "  return {g,mid,cy,white,black,label,pill,skip,sound,play};\n}\n"
    return bridge + surface + common + (web / "ink.js").read_text() + (web / "mini.js").read_text()


def demo_code(web):
    # Retain the chapter/style menus, copy fallback, media source loading
    # and output watchdog. Both buffers share one rate and one time origin.
    script = (CADENCE / "web/demo.js").read_text()
    script = swap(script, "  function now(){", (web / "rate.js").read_text() + "  function now(){")
    script = swap(script, "head+Math.max(0,context.currentTime-started)",
                  "head+rate*Math.max(0,context.currentTime-started)")
    script = swap(script, "      current=next;", "      changeRate(next.rate);\n      current=next;")
    script = swap(script, "node.buffer=buffer;", "node.buffer=buffer;node.playbackRate.value=rate;")
    script = swap(script, CLEAR["excerpt"](script, "const art=byId(", "const deck=soundtrack"), "")
    script = swap(script, "width:742", "width:468")
    script = swap(script, "mountTransport(", "mountMini(")
    script = swap(script, "track:album,start:32,", """track:album,start:32,cover:byId("cover"),
  expanded:new URLSearchParams(location.search).has("expanded"),""")
    return script


def bundle():
    web = HERE / "web"
    base = CADENCE / "web"
    shader = CLEAR["label_band"]((RELAY / "glass/optics.wgsl").read_text()) + (RELAY / "web/glass.wgsl").read_text()
    gpu = swap((RELAY / "web/glass.js").read_text(), "h = 176", "h = Math.ceil((p.h+66)/32)*32")
    gpu = swap(gpu, "photoCrop({width, height, image}) {", """photoCrop({width, height, image, crop}) {
  if(crop){
    const [u,v,dx,dy]=photoCrop({width:crop.width,height:crop.height,image});
    return [u+crop.left*dx,v+crop.top*dy,dx,dy];
  }""")
    cpu = CLEAR["label_band"]((RELAY / "web/canvas.js").read_text(), True)
    wasm = b64(OUT / "mini.wasm")
    code = f'const bytes=Uint8Array.from(atob("{wasm}"),c=>c.charCodeAt(0));\nconst shader=\x60{shader}\x60;\n'
    code += gpu + cpu + adapter(web) + "\nconst createMini=transportEngine(bytes);\n"
    css = (base / "transport.css").read_text() + (web / "mini.css").read_text()
    (OUT / "CadenceMini.mjs").write_text(code + "export { createMini, mountMini };\n")
    (OUT / "CadenceMini.css").write_text(css)
    page = (base / "index.html").read_text().replace("Cadence", "Cadence Mini").replace("Playhead", "Waveform")
    page = swap(page, "An orange coupe on the coast road at dusk", "A lone sailboat off the coast at sunset")
    page = swap(page, '<div id="stage">', '<img id="cover" hidden alt="" src="data:image/jpeg;base64,COVER"><div id="stage">')
    page = swap(page, "/*STYLE*/", (base / "demo.css").read_text() + css + (web / "demo.css").read_text())
    track = (ART / "Pacific.json").read_text()
    sources = json.dumps([b64(ART / name) for name in ("Original.mp3", "Air.mp3")])
    demo = f"const album={track};\nconst mixes={sources};\n" + demo_code(web)
    page = swap(page, "ARTWORK", b64(HERE / "art/BlueHour.jpg"))
    page = swap(page, "COVER", b64(ART / "Pacific.jpg"))
    page = swap(page, "/*SCRIPT*/", code + demo)
    for name, flag in (("Mini.html", "false"), ("Inline.html", "true")):
        output = swap(page, "EMBED_FLAG", flag)
        if flag == "true":
            output = swap(output, "100dvh", "510px")
        (OUT / name).write_text(output)
        print(OUT / name)


def audio_source():
    original = (CADENCE / "apple/audio.inc").read_text()
    old_render = CLEAR["excerpt"](original, "static void cadence_render(", "@interface BKCadenceSamples")
    src = swap(original, "uint32_t ramp;", "uint32_t ramp, phase;\n    _Atomic(uint32_t) stride;")
    src = swap(src, old_render, (HERE / "apple/render.inc").read_text() + "\n")
    return src + "\n" + (HERE / "apple/rate.inc").read_text()


def test_audio():
    with tempfile.TemporaryDirectory(dir=OUT) as folder:
        binary = Path(folder) / "test-audio"
        src = (CADENCE / "tests/audio.m").read_text()
        src = swap(src, '#include "../apple/audio.inc"', audio_source())
        src = swap(src, "static void check_audio", (HERE / "tests/rates.inc").read_text() + "\nstatic void check_audio")
        src = swap(src, "        assert(energy > 1 && difference > 1);", """        assert(energy > 1 && difference > 1);
        rates(key, out, buffer);
        start = (uint32_t)bus->head - 882;""")
        binary.with_suffix(".m").write_text(src)
        run("xcrun", "clang", "-mmacosx-version-min=14.0", "-fobjc-arc", "-O2", "-Wall", "-Wextra",
            "-Werror", "-framework", "AVFAudio", "-framework", "Foundation", binary.with_suffix(".m"), "-o", binary)
        run("env", "BK_CADENCE_OFFLINE=1", binary, ART)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("target", choices=["test", "stage", "wasm", "web", "apple", "mac", "ios"])
    target = parser.parse_args().target
    if target in ("apple", "mac", "ios"):
        runpy.run_path(str(HERE / "apple/stage.py"))["stage"](packages, target, audio_source())
        return
    packages(SOURCE)
    if target == "stage":
        return
    if target == "test":
        run("blood", "check", "--all-errors")
        run("blood", "lint")
        run("blood", "test", "transport")
        run("blood", "test", "core")
    run("blood", "build", "mini_web.open", "--target", "wasm32-unknown-unknown",
        "--emit", "cdylib", "--opt", "z", "-o", OUT / "mini.wasm")
    if target != "wasm":
        bundle()
    if target == "test":
        run("node", HERE / "tests/wasm.cjs", cwd=ROOT)
        if sys.platform == "darwin":
            test_audio()


if __name__ == "__main__":
    main()
