"""Reduce the retained 60 Hz virtual-display wheel traces. See Benchmarks/README.md."""
from collections import defaultdict
import csv
from pathlib import Path
from statistics import median


def main():
    trials = defaultdict(list)
    with Path(__file__).with_name("legacy_wheel.csv").open(newline="") as stream:
        for item in csv.DictReader(stream):
            trial = trials[item.pop("trial")]
            row = {k: float(v) if v else None for k, v in item.items()}
            if row["index"] != len(trial) or abs(row["prepared_ms"] + row["after_prepare_ms"] - row["acquired_ms"]) > .0011:
                raise ValueError("inconsistent trace row")
            trial.append(row)

    print("| Trial | Occluded | Link ms | Records / 80 | Lower middle ms | Upper middle ms | Recorded Hz¹ |")
    print("|---|---|---:|---:|---:|---:|---:|")
    for name, trial in trials.items():
        times = sorted(r["acquired_ms"] for r in trial)
        n = len(times)
        hz = f"{(n - 1) * 1e6 / trial[-1]['event_us']:.1f}" if n == 80 else "—"
        print(f"| {name} | {'yes' if trial[0]['occluded'] else 'no'} | {trial[0]['link_ms']:.3f} | {n} "
              f"| {times[(n - 1) // 2]:.3f} | {times[n // 2]:.3f} | {hz} |")
    print("\n¹ Shown only where each attempted input had a record.\n")
    rows = [r for trial in trials.values() for r in trial]
    print(f"{len(rows)} records for {len(trials) * 80} wheel calls, "
          f"{sum(r['presented'] > 0 for r in rows)} positive presentation timestamps")
    for band, sample in (("Under 2 ms", [r for r in rows if r["acquired_ms"] < 2]),
                         ("15–18 ms", [r for r in rows if 15 <= r["acquired_ms"] <= 18])):
        follow = [r["until_next_us"] for r in sample if r["until_next_us"] is not None]
        print(f"{band} ({len(sample)} records). Median before/after shaping "
              f"{median(r['prepared_ms'] for r in sample):.3f} / {median(r['after_prepare_ms'] for r in sample):.3f} ms. "
              f"At least 12 ms after shaping in {sum(r['after_prepare_ms'] >= 12 for r in sample)}. "
              f"Next recorded input within 500 µs in {sum(0 <= gap <= 500 for gap in follow)}/{len(follow)}.")


if __name__ == "__main__":
    main()
