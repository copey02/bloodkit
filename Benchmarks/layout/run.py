"""Measure window resizes, a mixed-height list and fold transitions without a window."""
import argparse
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile

from report import SCENARIOS, report
from stage import HERE, ROOT, stage, toolchain


def command(*args):
    return subprocess.check_output(args, cwd=ROOT, text=True).strip()


def build(ws, blood):
    stage(ws)
    binary = ws / "layout-bench"
    # The flags of scripts/build-mac.sh for a release.
    subprocess.run([blood, "build", "layoutbench.main", "--release", "--opt", "3", "--lto", "thin", "-o", binary],
                   cwd=ws, check=True, env=dict(os.environ, MACOSX_DEPLOYMENT_TARGET="15.0"))
    return binary


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--scenario", choices=list(SCENARIOS), action="append", help="repeat for several; default all")
    parser.add_argument("--runs", type=int, default=5, help="fresh processes per scenario")
    parser.add_argument("--out", type=Path, help="new directory for logs, provenance and reports")
    args = parser.parse_args()
    if args.runs < 1:
        parser.error("--runs must be positive")
    blood = shutil.which(os.environ.get("BLOOD", "blood"))
    if not blood:
        parser.error("put Blood on PATH")
    version = command(blood, "--version")
    if version.split()[:2] != ["blood", toolchain()]:
        parser.error(f"use Blood {toolchain()}")
    scenarios = [s for s in SCENARIOS if s in (args.scenario or SCENARIOS)]
    start = datetime.now(timezone.utc)
    out = (args.out or ROOT / "build" / start.strftime("layout-%Y%m%d-%H%M%S")).resolve()
    if out.exists():
        parser.error(f"use a new output directory: {out}")
    git = (ROOT / ".git").exists()
    meta = dict(utc=start.isoformat(), scenarios=scenarios, runs=args.runs, blood=version,
                macos=command("sw_vers"), xcode=command("xcodebuild", "-version"),
                chip=command("sysctl", "-n", "machdep.cpu.brand_string"),
                revision=command("git", "rev-parse", "HEAD") if git else None,
                dirty=bool(command("git", "status", "--porcelain")) if git else None,
                files={p.name: hashlib.sha256(p.read_bytes()).hexdigest()
                       for p in sorted(HERE.iterdir()) if p.suffix in (".blood", ".m", ".py")})
    with tempfile.TemporaryDirectory(prefix="bk_layout.", dir="/tmp") as temp:
        os.environ["BLOOD_CACHE_DIR"] = str(Path(temp) / "blood-cache")
        binary = build(Path(temp).resolve() / "ws", blood)
        out.mkdir(parents=True)
        print(f"Saving results in {out}", flush=True)
        meta["load_before"] = os.getloadavg()
        for n in range(1, args.runs + 1):
            for scenario in scenarios:
                subprocess.run([binary, "--scenario", scenario, "--test-out", out / f"{scenario}-{n}.csv"],
                               check=True, timeout=120)
        meta["load_after"] = os.getloadavg()
    (out / "run.json").write_text(json.dumps(meta, indent=2) + "\n")
    print(report(out), end="")


if __name__ == "__main__":
    main()
