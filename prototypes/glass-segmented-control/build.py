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
