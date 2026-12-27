"""Validate the logs of a run and summarize its frame times."""
import argparse
import csv
import json
import math
from pathlib import Path


FIELDS = ("frame phase width offset first_row end_row content_h passes owes_frame presents drawn_width glyphs "
          "encode_ms gpu_ms wait_ms frame_ms").split()
REAL = {"offset", "content_h", "encode_ms", "gpu_ms", "wait_ms", "frame_ms"}
# Numbered as in bench.blood
PHASES = ("warmup", "narrow", "widen", "steady", "jump", "unfold", "fold", "prepare")
UNMEASURED = {"warmup", "prepare"}
WARMUP = 20
SCENARIOS = {
    "form_resize_200": {"narrow": 60, "widen": 60},
    "mixed_rows_100k": {"steady": 100, "jump": 20},
    "duo_width_flip": {"unfold": 30, "fold": 30},
}
BUDGETS = {"over_8_33_ms": 1000 / 120, "over_16_67_ms": 1000 / 60}


def require(ok, message):
    if not ok:
        raise ValueError(message)


def percentile(values, p):
    """The value at sorted[count * p / 100], as in Benchmarks/mac/metrics.py. `p` is a whole number."""
    return sorted(values)[len(values) * p // 100]


def slowest_mean(values):
    """The mean of the slowest 1% of the frames, rounded up to a whole frame."""
    slow = sorted(values)[-math.ceil(len(values) / 100):]
    return sum(slow) / len(slow)


def stats(values):
    require(values and all(math.isfinite(v) and v > 0 for v in values), "missing or invalid frame times")
    return dict(frames=len(values), p50_ms=percentile(values, 50), p95_ms=percentile(values, 95),
                p99_ms=percentile(values, 99), slowest_1pct_ms=slowest_mean(values), max_ms=max(values),
                **{name: sum(v > limit for v in values) for name, limit in BUDGETS.items()})


def parse(row):
    require(set(row) == set(FIELDS) and None not in row.values(), "missing or extra values")
    values = {k: float(row[k]) if k in REAL else int(row[k]) for k in FIELDS}
    require(all(math.isfinite(v) and v >= 0 for v in values.values()), "invalid number")
    require(values["phase"] < len(PHASES), "unknown phase")
    values["phase"] = PHASES[values["phase"]]
    return values


def read_trial(path):
    lines = path.read_text().splitlines()
    require(lines and lines[-1] == "LAYOUT_PASS", f"{path}: no successful completion")
    reader = csv.DictReader(lines[:-1])
    require(reader.fieldnames == FIELDS, f"{path}: wrong columns")
    return [parse(row) for row in reader]


def validate(rows, scenario):
    """Return the measured frames of a trial whose every frame drew what it should have."""
    require([r["frame"] for r in rows] == list(range(len(rows))), "missing frame")
    require([r["phase"] for r in rows[:WARMUP]] == ["warmup"] * WARMUP, "missing warm-up")
    measured = [r for r in rows if r["phase"] not in UNMEASURED]
    counts = {}
    for r in measured:
        counts[r["phase"]] = counts.get(r["phase"], 0) + 1
    require(counts == SCENARIOS[scenario], f"wrong frame counts {counts}")
    for r in rows:
        columns = 2 if scenario == "duo_width_flip" and r["width"] == 820 else 1
        require(r["presents"] == columns and r["drawn_width"] == r["width"], "wrong surfaces drawn")
        require(r["glyphs"] and r["passes"] and r["gpu_ms"], "empty frame")
        require(r["owes_frame"] in (0, 1), "invalid frame request")
    widths = [r["width"] for r in measured]
    if scenario == "form_resize_200":
        require(len(set(widths)) == len(widths) and min(widths) == 360, "a width came twice or is missing")
        heights = [r["content_h"] for r in sorted(measured, key=lambda r: r["width"])]
        require(heights == sorted(heights, reverse=True) and heights[0] > heights[-1], "the rows did not wrap")
    elif scenario == "mixed_rows_100k":
        require(len({r["offset"] for r in measured}) == len(measured), "the list did not move")
        require(set(widths) == {800}, "wrong width")
        require(all(0 <= r["first_row"] < r["end_row"] <= 100_000 for r in measured), "invalid Mac viewport")
        jumps = set()
        for i in range(0, len(measured), 6):
            group = measured[i:i + 6]
            require([r["phase"] for r in group] == ["steady"] * 5 + ["jump"], "wrong jump cadence")
            # A single 48 pt step can stay on the same row while heights settle.
            require(group[4]["first_row"] > group[0]["first_row"], "steady viewport did not advance")
            # Even the shorter jumps cover about 1.48 million points, tens of thousands of rows.
            dest = group[5]["first_row"]
            require(abs(dest - group[4]["first_row"]) >= 10_000, "no distant jump")
            require(dest not in jumps, "repeated jump destination")
            jumps.add(dest)
    else:
        require(widths == [820, 390] * 30, "wrong widths")
        target = 0
        previous = -1
        for before, r in zip(rows, rows[1:]):
            if r["phase"] in ("unfold", "fold"):
                require(before["phase"] == "prepare" and not before["owes_frame"]
                        and before["width"] == (390 if r["phase"] == "unfold" else 820), "the list was not at rest")
                require(before["first_row"] > previous, "prepared viewport did not advance")
                previous = before["first_row"]
                target += 60
                for frame in (before, r):
                    require(frame["first_row"] <= target < frame["end_row"] <= 4000,
                            f"row {target} outside the {frame['phase']} viewport")
    return measured


def summarize(trials):
    """`trials` maps a scenario to the rows of each of its runs. All frames of all runs count alike."""
    out = {}
    for scenario, runs in trials.items():
        frames = [validate(rows, scenario) for rows in runs]
        pooled = [r for rows in frames for r in rows]
        medians = [percentile([r["frame_ms"] for r in rows], 50) for rows in frames]
        out[scenario] = dict(
            runs=len(frames), all=stats([r["frame_ms"] for r in pooled]),
            phases={p: stats([r["frame_ms"] for r in pooled if r["phase"] == p]) for p in SCENARIOS[scenario]},
            run_p50_ms=medians,
            encode_p50_ms=percentile([r["encode_ms"] for r in pooled], 50),
            gpu_p50_ms=percentile([r["gpu_ms"] for r in pooled], 50),
        )
        if scenario == "duo_width_flip":
            out[scenario]["wants_frame"] = sum(r["owes_frame"] for r in pooled)
    return out


def table(results):
    lines = ["| Scenario | Frames | p50 | p95 | p99 | Slowest 1% | Max | > 8.33 ms | > 16.67 ms |",
             "|---|---:|---:|---:|---:|---:|---:|---:|---:|"]
    for scenario, result in results.items():
        for name, s in [(f"`{scenario}`", result["all"]), *((f"– {p}", s) for p, s in result["phases"].items())]:
            times = " | ".join(f"{s[k]:.2f}" for k in ("p50_ms", "p95_ms", "p99_ms", "slowest_1pct_ms", "max_ms"))
            lines.append(f"| {name} | {s['frames']} | {times} | {s['over_8_33_ms']} | {s['over_16_67_ms']} |")
    if "duo_width_flip" in results:
        duo = results["duo_width_flip"]
        lines.extend(["", f"{duo['wants_frame']} of {duo['all']['frames']} Duo transitions requested another frame."])
    return "\n".join(lines) + "\n"


def report(out):
    meta = json.loads((out / "run.json").read_text())
    trials = {s: [read_trial(out / f"{s}-{n}.csv") for n in range(1, meta["runs"] + 1)] for s in meta["scenarios"]}
    results = summarize(trials)
    text = table(results)
    (out / "results.json").write_text(json.dumps(dict(run=meta, scenarios=results), indent=2) + "\n")
    (out / "summary.md").write_text(text)
    return text


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("run", type=Path, help="directory written by run.py")
    print(report(parser.parse_args().run), end="")
