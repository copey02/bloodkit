"""Measure Mac input, presentation and frame pacing relative to the window's own display link."""
import argparse
import csv
import hashlib
import json
import os
from pathlib import Path
import random
import subprocess
import sys
import tempfile
from datetime import datetime, timezone

from build import HERE, MAC, ROOT, build
from metrics import measurements


def cli(argv=None):
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--hz", nargs="+", type=int, choices=(0, 60, 120), default=[60, 120],
                   help="requested window display-link rate (0 keeps the host range)")
    p.add_argument("--present-hz", type=int, choices=(0, 60), default=0,
                   help="request a minimum drawable duration of 1/60 s in the trace build (0 leaves Metal alone)")
    p.add_argument("--drawables", nargs="+", type=int, choices=(0, 2, 3), default=[0],
                   help="window drawable pool limits to compare (0 keeps the host setting)")
    p.add_argument("--runs", type=int, default=3, help="repetitions of each phase")
    p.add_argument("--phases", type=int, default=8, help="equally spaced start phases in one refresh")
    p.add_argument("--count", type=int, help="events per trial, 12 to 240 (72 drags or 80 wheel events)")
    p.add_argument("--workload", choices=("drag", "wheel", "wheel-drawable"), default="drag",
                   help="async drag, stock wheel, or wheel with the earlier async path in a temporary build")
    p.add_argument("--source", choices=("loop", "queued", "relative"), default="loop",
                   help="120 Hz from the loop, an independent 120 Hz producer, or an 8 ms pump after each input")
    p.add_argument("--poll", choices=("window", "app"), help="poll for one window (drag) or app-wide (wheel)")
    p.add_argument("--plain", action="store_true", help="unmodified host, CPU timings only")
    p.add_argument("--output", type=Path, help="new output directory (default: a fresh temporary directory)")
    args = p.parse_args(argv)
    if args.count is None:
        args.count = 72 if args.workload == "drag" else 80
    if args.poll is None:
        args.poll = "window" if args.workload == "drag" else "app"
    if args.plain and (args.workload == "wheel-drawable" or args.present_hz or any(args.drawables)):
        p.error("presentation controls change the host and cannot be plain")
    if (args.present_hz or any(args.drawables)) and args.workload == "wheel":
        p.error("stock wheel frames use step surfaces and have no drawable controls")
    if args.source == "relative" and (args.poll != "app" or args.workload == "drag"):
        p.error("the relative pump uses app-wide polling and a wheel workload")
    if not (1 <= args.runs <= 50 and 1 <= args.phases <= 32 and 12 <= args.count <= 240):
        p.error("use 1–50 runs, 1–32 phases and 12–240 events")
    if len(set(args.hz)) != len(args.hz):
        p.error("each requested rate must be distinct")
    if len(set(args.drawables)) != len(args.drawables) or (0 in args.drawables and len(args.drawables) > 1):
        p.error("use the default drawable count alone or distinct limits")
    return args


def query(*cmd):
    p = subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True)
    return p.stdout.strip() if not p.returncode else None


def digest(files):
    h = hashlib.sha256()
    for path in sorted(files):
        h.update(str(path.relative_to(ROOT)).encode() + b"\0")
        h.update(hashlib.sha256(path.read_bytes()).digest())
    return h.hexdigest()


def environment():
    return {
        "started_utc": datetime.now(timezone.utc).isoformat(),
        "commit": query("git", "rev-parse", "HEAD"),
        "host_sha256": digest(p for p in MAC.rglob("*") if p.suffix in (".inc", ".h", ".m", ".metallib")),
        "driver_sha256": digest(p for p in HERE.iterdir() if p.suffix in (".h", ".m", ".py")),
        "macos": query("sw_vers", "-productVersion"), "build": query("sw_vers", "-buildVersion"),
        "chip": query("sysctl", "-n", "machdep.cpu.brand_string"), "xcode": query("xcodebuild", "-version"),
        "python": sys.version.split()[0], "clock": "CACurrentMediaTime seconds",
    }


def save_json(path, data):
    path.write_text(json.dumps(data, indent=2, allow_nan=False) + "\n")


def save_csv(path, records):
    with path.open("w", newline="") as stream:
        writer = csv.DictWriter(stream, list(records[0]))
        writer.writeheader()
        writer.writerows(records)


def fmt(value):
    return f"{value:.2f}" if isinstance(value, float) else str(value) if value is not None else "—"


def coverage(row):
    return "/".join(str(row[k]) for k in ("visible", "dropped", "unknown")) if row["visible"] is not None else "—"


def summary(records):
    row = records[0]
    lines = [f"# Mac {row['workload']} trials with {row['source']} input", "",
             f"Poll {row['poll']}, trace {row['trace']}, drawable duration request "
             + (f"1/{row['present_hz']} s." if row["present_hz"] else "unchanged."), "",
             "Every row is one fresh window. Times are milliseconds. The two middle values use every input.",
             "Presentation covers the newest input of each displayed batch. Coverage counts displayed, dropped and "
             "unknown input batches. See trials.csv for empty frames. A dash means unavailable.", "",
             "| Hz requested | Pool | Run | Phase | Link Hz | Input Hz | Frames | Lower | Upper | P95 | Oldest | Newest | Presented | Coverage |",
             "|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|"]
    fields = "hz max_drawables run phase link_hz input_hz frames lower_ms upper_ms p95_ms oldest_ms newest_ms present_ms".split()
    for row in sorted(records, key=lambda r: (r["hz"], r["max_drawables"], r["run"], r["phase"])):
        lines.append("| " + " | ".join(fmt(row[k]) for k in fields) + " | " + coverage(row) + " |")
    return "\n".join(lines) + "\n"


def main():
    args = cli()
    if args.output:
        out = args.output.resolve()
        out.mkdir(parents=True, exist_ok=False)
    else:
        out = Path(tempfile.mkdtemp(prefix="bloodkit-mac-"))
    print("Writing results to", out, flush=True)
    meta = environment()
    meta["options"] = vars(args).copy()
    del meta["options"]["output"]
    save_json(out / "environment.json", meta)
    # Alternate rates and start phases in reproducibly shuffled order within each repetition.
    tests = [(hz, p, pool) for hz in args.hz for p in range(args.phases) for pool in args.drawables]
    results, batches = [], []
    with tempfile.TemporaryDirectory(prefix="bloodkit-host-") as tmp:
        binary = build(Path(tmp), not args.plain, args.workload == "wheel-drawable", args.present_hz)
        for rep in range(1, args.runs + 1):
            order = tests.copy()
            random.Random(rep).shuffle(order)
            for hz, phase, pool in order:
                name = f"r{rep}-{hz}hz-p{phase}" + (f"-d{pool}" if pool else "")
                raw = out / (name + ".json")
                phase_fraction = phase / args.phases
                case = dict(name=name, run=rep, hz=hz, phase=phase_fraction, count=args.count,
                            source=args.source, poll=args.poll, trace=not args.plain, workload=args.workload,
                            present_hz=args.present_hz, requested_drawables=pool)
                case["load"] = os.getloadavg()[0]
                subprocess.run([binary, raw, str(hz), str(args.count), str(phase_fraction), args.source,
                                args.poll, args.workload, str(pool)], check=True, timeout=30)
                trial = dict(case, **json.loads(raw.read_text()))
                save_json(raw, trial)
                stats, members = measurements(trial)
                results.append(dict(case, **stats))
                batches.extend(dict(name=name, **b) for b in members)
                print(f"{name:16} {stats['frames']:3} frames   middle {stats['lower_ms']:.2f} / "
                      f"{stats['upper_ms']:.2f} ms   P95 {stats['p95_ms']:.2f} ms   "
                      f"newest to display {fmt(stats['present_ms'])} ms   coverage {coverage(stats)}", flush=True)
    save_csv(out / "trials.csv", results)
    save_csv(out / "batches.csv", batches)
    (out / "summary.md").write_text(summary(results))
    print(f"{len(results)} trials, {sum(r['inputs'] for r in results)} ordered input events")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, RuntimeError, subprocess.SubprocessError) as error:
        sys.exit(str(error))
