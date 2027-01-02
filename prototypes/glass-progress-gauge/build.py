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
    demo = dest / "example/src/demo.blood"
    patch(demo, '"Liquid"', '"Dial"')
    patch(demo, '1u32 => "gauge"', '1u32 => "ring"')
    patch(dest / "example/src/tests.blood",
          'liquid.lenses[0].kind == "gauge" && liquid.lenses[0].amount == halokit.liquid_height(t.amount)',
          'liquid.lenses[0].kind == "ring" && liquid.lenses[0].amount == t.amount * 0.75')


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
        apple.stage(packages, target)
        manifest = apple.NATIVE / "bk.json"
        patch(manifest, '"dev.bloodkit.halo"', '"dev.bloodkit.gauge"')
        patch(manifest, '"Halo"', '"Gauge"')
        return
    packages(halo.SOURCE)
    if target == "test":
        run("blood", "check", "--all-errors")
        run("blood", "lint")
        for name in ("core", "example"):
            run("blood", "test", name)
    run("blood", "build", "halo_web.open", "--target", "wasm32-unknown-unknown",
             "--emit", "cdylib", "--opt", "z", "-o", OUT / "halo.wasm")
    stage("web")
    shutil.copytree(BASE / "glass", OVERLAY / "glass", dirs_exist_ok=True)
    halo.HERE = OVERLAY
    halo.bundle()
    if target == "test":
        sweep = OVERLAY / "wasm.cjs"
        sweep.write_text((BASE / "tests/wasm.cjs").read_text()
                         .replace("../../../build/progress-gauge/", "../")
                         .replace("../web/bridge.js", "./web/bridge.js"))
        run("node", sweep)


if __name__ == "__main__":
    main()
