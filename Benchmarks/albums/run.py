"""Measure album-grid cache pressure and a control on AppKit and Mac Catalyst."""
import argparse
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

from stage import HERE, ROOT, toolchain


def command(*args):
    return subprocess.check_output(args, cwd=ROOT, text=True).strip()


def build(ws, host, policy):
    flags = ["--retain-all"] if policy == "retain" else []
    subprocess.run([sys.executable, "-B", HERE / "stage.py", ws, *flags], check=True)
    if host == "mac":
        args = ["./scripts/build-mac.sh", "--app", "albums", "--name", "AlbumGrid",
                "--bundle-id", "dev.bloodkit.bench.albums", "--out-dir", ws / "out"]
        app = ws / "out/AlbumGrid.app"
    else:
        args = ["/bin/bash", "-euc", """
            source ./scripts/lib-catalyst.sh
            build_catalyst "$PWD" albums AlbumGridCat dev.bloodkit.bench.albums.cat "$PWD/bloodkit/mac/albums.m"
        """]
        app = ws / "AlbumGridCat.app"
    subprocess.run(args, cwd=ws, check=True)
    subprocess.run(["codesign", "--verify", "--strict", app], check=True)
    return app


def trial(app, host, side, output):
    ws = app.parent if host == "catalyst" else app.parents[1]
    # The host helper passes paths through its launcher. Use only internal temporary paths there.
    raw = ws / output.name
    if host == "mac":
        args = [app / "Contents/MacOS/AlbumGrid", "--bk-background",
                "--test-out", raw, "--pics", ws / str(side)]
    else:
        args = ["/bin/bash", "-euc", """
            source ./scripts/lib-catalyst.sh
            run_catalyst "$1" "$2" ALBUM_ 100 --pics "$3" >/dev/null
        """, "albums", app, raw, ws / str(side)]
    try:
        subprocess.run(args, cwd=ws, check=True, timeout=120)
    finally:
        if raw.exists():
            shutil.copyfile(raw, output)
    if not output.read_text().endswith("ALBUM_PASS\n"):
        raise ValueError(f"Incomplete trial: {output}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", choices=["mac", "catalyst", "both"], default="both")
    parser.add_argument("--runs", type=int, default=3, help="pairs per host and image size")
    parser.add_argument("--out", type=Path, help="new directory for logs, provenance and reports")
    args = parser.parse_args()
    if args.runs < 1:
        parser.error("--runs must be positive")
    os.environ["BK_BACKGROUND"] = "1"
    os.environ["BLOOD"] = shutil.which("blood") or "blood"
    pin = toolchain()
    blood = command(os.environ["BLOOD"], "--version")
    if blood.split()[:2] != ["blood", pin]:
        parser.error(f"use Blood {pin}")
    hosts = ["mac", "catalyst"] if args.host == "both" else [args.host]
    start = datetime.now(timezone.utc)
    out = (args.out or ROOT / "build" / start.strftime("albums-%Y%m%d-%H%M%S")).resolve()
    if out.exists():
        parser.error(f"use a new output directory: {out}")
    print(f"Saving results in {out}", flush=True)
    git = (ROOT / ".git").exists()
    meta = dict(utc=start.isoformat(), hosts=hosts, runs=args.runs, blood=blood, stock_bytes=64 << 20,
                macos=command("sw_vers"), xcode=command("xcodebuild", "-version"),
                chip=command("sysctl", "-n", "machdep.cpu.brand_string"),
                revision=command("git", "rev-parse", "HEAD") if git else None,
                dirty=bool(command("git", "status", "--porcelain")) if git else None,
                files={p.name: hashlib.sha256(p.read_bytes()).hexdigest()
                       for p in sorted(HERE.iterdir()) if p.suffix in (".blood", ".m", ".py")},
                trials=[])
    out.mkdir(parents=True)
    manifest = out / "run.json"
    with tempfile.TemporaryDirectory(prefix="bk_albums.", dir="/tmp") as temp:
        os.environ["BLOOD_CACHE_DIR"] = str(Path(temp) / "blood-cache")
        for host in hosts:
            # Serial builds, isolated from the caller's package and compiler caches.
            apps = {p: build(Path(temp).resolve() / f"{host}-{p}", host, p) for p in ("stock", "retain")}
            for n in range(1, args.runs + 1):
                for side in ((128, 256) if n % 2 else (256, 128)):
                    order = ("stock", "retain") if (n % 2 == 1) == (side == 128) else ("retain", "stock")
                    for policy in order:
                        name = f"{host}-{side}-{n}-{policy}.log"
                        print(f"Measuring {name}", flush=True)
                        meta["trials"].append(name)
                        manifest.write_text(json.dumps(meta, indent=2) + "\n")
                        trial(apps[policy], host, side, out / name)
    subprocess.run([sys.executable, "-B", HERE / "report.py", out], check=True)


if __name__ == "__main__":
    main()
