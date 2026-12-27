"""Repeat the Mac matrix in RESULTS.md or summarize the retained trial records."""
import argparse
from collections import defaultdict
import csv
from itertools import product
import json
from pathlib import Path
from statistics import median
import subprocess
import sys

from build import HERE
from metrics import check
from run import cli as options

# Each command runs both link requests in shuffled order per repetition.
CASES = {
    "drag": "",
    "drag-plain": "--plain",
    "wheel": "--workload wheel --source relative",
    "wheel-queue": "--workload wheel --source queued",
    "wheel-plain": "--workload wheel --source queued --plain",
    "async": "--workload wheel-drawable --source relative",
    "async-queue": "--workload wheel-drawable --source queued",
    "min": "--workload wheel-drawable --source relative --present-hz 60 --drawables 2 3",
    "min-queue": "--workload wheel-drawable --source queued --present-hz 60 --drawables 2 3",
}


def command(label):
    flags = CASES[label].split()
    if label != "drag":
        flags += ["--phases", "4"]
    return flags


def run(root):
    root.mkdir(parents=True, exist_ok=False)
    common = None
    rows = []
    for label in CASES:
        folder = root / label
        subprocess.run([HERE.parent / "run-mac.sh", *command(label), "--output", folder], check=True)
        info = json.loads((folder / "environment.json").read_text())
        for row in read(folder / "trials.csv"):
            before = json.loads((folder / (row["name"] + ".json")).read_text())["before"]
            del before["max_drawables"]
            identity = (before, {k: v for k, v in info.items() if k not in ("started_utc", "options")})
            common = common or identity
            check(identity == common, "host, source or display changed across trials")
            rows.append(dict(case=label, **row))
    verify(rows)
    path = root / "reference.csv"
    with path.open("x", newline="") as stream:
        writer = csv.DictWriter(stream, list(rows[0]), lineterminator="\n")
        writer.writeheader()
        writer.writerows(rows)
    return path


def read(path):
    with path.open(newline="") as stream:
        return list(csv.DictReader(stream))


def verify(rows):
    expected = {}
    for label in CASES:
        args = options(command(label))
        for rate, rep, pool, phase in product(args.hz, range(1, args.runs + 1), args.drawables, range(args.phases)):
            expected[label, rate, rep, pool, phase / args.phases] = args
    for r in rows:
        key = (r["case"], int(r["hz"]), int(r["run"]), int(r["requested_drawables"]), float(r["phase"]))
        check(key in expected, f"duplicate or unexpected trial {key}")
        args = expected.pop(key)
        for field in ("workload", "source", "poll", "present_hz", "count"):
            check(r[field] == str(getattr(args, field)), f"unexpected {field} in {key}")
        check(r["trace"] == str(not args.plain), f"wrong trace mode in {key}")
        check(not key[3] or int(r["max_drawables"]) == key[3], f"wrong drawable count in {key}")
        n = int(r["inputs"])
        frames = int(r["frames"]) - int(r["empty"])
        check(n == int(r["count"]) == frames + int(r["superseded"]), "incomplete input coverage")
        check((r["visible"] != "") == (not args.plain and args.workload != "wheel"), "wrong display sample type")
        if r["visible"] != "":
            check(sum(int(r[k]) for k in ("visible", "dropped", "unknown")) == frames, "incomplete display coverage")
            check(sum(int(r["empty_" + k]) for k in ("visible", "dropped", "unknown")) == int(r["empty"]),
                  "incomplete empty-frame coverage")
    check(not expected, f"{len(expected)} trials missing")


def value(rows, field):
    samples = [float(r[field]) for r in rows if r[field] != ""]
    if not samples:
        return "—"
    return f"{median(samples):.2f} ({min(samples):.2f}–{max(samples):.2f})"


def report(rows):
    verify(rows)
    grouped = defaultdict(list)
    for r in rows:
        grouped[r["case"], int(r["hz"]), int(r["max_drawables"])].append(r)
    for fields in (
        "link_hz input_hz median_ms p95_ms oldest_ms newest_ms present_ms",
        "producer_hz dispatch_p95_ms to_acquire_ms wait_ms display_gap_ms",
        "first_stall slow_wait_ms slow_cpu_ms",
    ):
        keys = fields.split()
        print("| Case | Link | Pool | Trials | Stalled | " + " | ".join(keys) + " |")
        print("|---|" + "---:|" * (4 + len(keys)))
        for (label, hz, pool), trials in sorted(grouped.items(), key=lambda item: (list(CASES).index(item[0][0]), *item[0][1:])):
            stalls = sum(r["first_stall"] != "" for r in trials) if trials[0]["slow_count"] else "—"
            print(f"| {label} | {hz} | {pool} | {len(trials)} | {stalls} | "
                  + " | ".join(value(trials, k) for k in keys) + " |")
        print()


if __name__ == "__main__":
    cli = argparse.ArgumentParser(description=__doc__)
    source = cli.add_mutually_exclusive_group()
    source.add_argument("--run", type=Path, help="run the complete suite in a new directory")
    source.add_argument("--csv", type=Path, default=HERE / "reference.csv", help="summarize a saved matrix")
    args = cli.parse_args()
    try:
        report(read(run(args.run.resolve()) if args.run else args.csv))
    except (OSError, ValueError, subprocess.SubprocessError) as error:
        sys.exit(str(error))
