"""Validate and summarize a run directory or the published step CSV."""
import argparse
import csv
from itertools import product
import json
import math
from pathlib import Path
from statistics import median


INFO = "host side pair policy".split()
STEP = ("phase target width height scale frames visible visited requests replies canceled late evicted peak_pending "
        "entries first_loads base_pixels pool_bytes elapsed_ms hits hit_us misses miss_us reply_us").split()
REAL = {"width", "height", "scale", "elapsed_ms", "hit_us", "miss_us", "reply_us"}
HOSTS = ("mac", "catalyst")
POLICIES = ("stock", "retain")


def require(ok, message):
    if not ok:
        raise ValueError(message)


def read_trial(path):
    lines = path.read_text().splitlines()
    require(lines and lines[-1] == "ALBUM_PASS", f"{path}: no successful completion")
    reader = csv.DictReader(lines[:-1])
    require(reader.fieldnames == STEP, f"{path}: wrong columns")
    return list(reader)


def parse(row):
    require(set(row) == set(STEP) and None not in row.values(), "missing or extra step values")
    values = {"phase": row["phase"]}
    for k in STEP[1:]:
        value = float(row[k]) if k in REAL else int(row[k])
        require(math.isfinite(value) and value >= 0, f"invalid {k}")
        values[k] = value
    return values


def validate(rows, side, policy, stock_bytes=64 << 20):
    mip_bytes = 4 * sum((side >> n) ** 2 for n in range(side.bit_length()))
    # The published CSV and older manifests predate the resident-byte limit.
    limit = 320
    if policy == "stock":
        limit = min(256, 16000000 // side**2) if stock_bytes is None else min(320, stock_bytes // mip_bytes)
    fits = limit == 320
    require(len(rows) >= 4 and [r["phase"] for r in rows] ==
            ["forward"] * (len(rows) - 2) + ["warm", "return"], "incomplete step sequence")
    visited = entries = loaded = canceled = late = 0
    for r in rows:
        require(r["frames"] and r["elapsed_ms"] and 0 < r["visible"] <= r["hits"], "empty submission")
        require(min(r["width"], r["height"], r["scale"]) > 0, "empty viewport")
        q = r["requests"]
        require(r["first_loads"] == (2 if not fits and r["phase"] == "return" else 1), "wrong first-cover load count")
        canceled += r["canceled"]
        late += r["late"]
        require(q == r["replies"] + r["canceled"] and late <= canceled and q <= r["misses"]
                and 0 <= r["peak_pending"] <= q
                and bool(q) == bool(r["peak_pending"]), "incomplete or inconsistent decode")
        if r["phase"] == "forward":
            loaded += r["replies"]
            require(r["target"] == visited and 0 < r["visited"] - visited <= r["visible"]
                    and r["visited"] <= loaded <= 320, "gap or duplicate in forward coverage")
            visited = r["visited"]
        else:
            warm = r["phase"] == "warm"
            require(visited == r["visited"] == loaded == 320, "incomplete forward sweep")
            require(r["target"] == (240 if warm else 0), "wrong revisit")
            if warm or fits:
                require(q == r["evicted"] == 0, "unexpected change to a warm cache")
            else:
                require(r["replies"] >= r["visible"] and r["visible"] == rows[0]["visible"],
                        "missing visible reloads")
        entries += r["replies"] - r["evicted"]
        # Pending overscan counts against the entry limit until canceled.
        require(entries == r["entries"] and max(r["visible"], min(loaded, limit) - canceled) <= entries <= min(loaded, limit),
                "cache count mismatch")
        require(r["base_pixels"] == entries * side ** 2 and r["pool_bytes"] == entries * mip_bytes,
                "texture size mismatch")
        require(not fits or r["evicted"] == 0, "unexpected eviction")
    require(rows[-3]["entries"] == limit, "wrong final capacity")


def summary(groups, hosts, runs, stock_bytes=64 << 20):
    """One row per treatment, with every paired trial present exactly once."""
    expected = set(product(hosts, (128, 256), range(1, runs + 1), POLICIES))
    require(expected and set(groups) == expected, "incomplete or unexpected trial set")
    geometry = {}
    for key, rows in groups.items():
        host, side, pair, policy = key
        try:
            validate(rows, side, policy, stock_bytes)
            for r in rows:
                size = (r["width"], r["height"], r["scale"])
                require(size == geometry.setdefault(host, size), "viewport changed")
            other = groups[host, side, pair, "stock"]
            for field in ("target", "visible", "visited"):
                require([r[field] for r in rows] == [r[field] for r in other], f"different {field} between builds")
        except ValueError as e:
            raise ValueError(f"{key}: {e}") from e

    table = ["| Host | Side | Policy | Entries | Pool MiB | Forward p50 / p95 ms | Warm ms | Return ms | Reloaded |",
             "|---|---:|---|---:|---:|---:|---:|---:|---:|"]
    costs = ["| Host | Side | Policy | Hits ≤64 / ≥224 (ns) | Replies without / with eviction (µs) | Canceled | Late |",
             "|---|---:|---|---:|---:|---:|---:|"]
    for host, side, policy in product(hosts, (128, 256), POLICIES):
        trials = [groups[host, side, n, policy] for n in range(1, runs + 1)]
        times = sorted(r["elapsed_ms"] for trial in trials for r in trial[1:-2])
        end = trials[0][-3]
        warm, back = (median(t[i]["elapsed_ms"] for t in trials) for i in (-2, -1))
        reloaded = sorted({t[-1]["replies"] for t in trials})
        table.append(f"| {host} | {side} | {policy} | {end['entries']} | {end['pool_bytes'] / 2**20:.2f} | "
                     f"{median(times):.2f} / {times[math.ceil(.95 * len(times)) - 1]:.2f} | "
                     f"{warm:.2f} | {back:.2f} | {', '.join(map(str, reloaded))} |")
        steps = [r for t in trials for r in t]
        forward = [r for r in steps if r["phase"] == "forward"]

        def per(key, count, predicate, scale=1):
            rows = [r for r in forward if predicate(r)]
            n = sum(r[count] for r in rows)
            return f"{scale * sum(r[key] for r in rows) / n:.2f}" if n else "—"

        low = per("hit_us", "hits", lambda r: r["entries"] <= 64, 1000)
        high = per("hit_us", "hits", lambda r: r["entries"] >= 224, 1000)
        filling = per("reply_us", "replies", lambda r: not r["evicted"])
        evicting = per("reply_us", "replies", lambda r: r["evicted"])
        costs.append(f"| {host} | {side} | {policy} | {low} / {high} | {filling} / {evicting} | "
                     f"{sum(r['canceled'] for r in steps)} | {sum(r['late'] for r in steps)} |")
    return "\n".join(table + [""] + costs) + "\n"


def report(path):
    groups = {}
    stock_bytes = None
    if path.is_dir():
        data = json.loads((path / "run.json").read_text())
        hosts, runs = data["hosts"], data["runs"]
        stock_bytes = data.get("stock_bytes")
        require(hosts in (["mac"], ["catalyst"], list(HOSTS)) and runs >= 1, "invalid run settings")
        names = {f"{h}-{s}-{n}-{p}.log": (h, s, n, p) for h, s, n, p in
                 product(hosts, (128, 256), range(1, runs + 1), POLICIES)}
        require(sorted(data["trials"]) == sorted(names), "missing or duplicate trials")
        for name in data["trials"]:
            groups[names[name]] = [parse(row) for row in read_trial(path / name)]
    else:
        # The published reference always includes both hosts and three pairs per size.
        hosts, runs = HOSTS, 3
        with path.open() as f:
            reader = csv.DictReader(f)
            if reader.fieldnames == INFO + ["stock_bytes"] + STEP:
                stock_bytes = 64 << 20
            else:
                require(reader.fieldnames == INFO + STEP, "wrong reference columns")
            for row in reader:
                if stock_bytes is not None:
                    require(row.pop("stock_bytes") == str(stock_bytes), "wrong stock budget")
                key = row.pop("host"), int(row.pop("side")), int(row.pop("pair")), row.pop("policy")
                groups.setdefault(key, []).append(parse(row))
    table = summary(groups, hosts, runs, stock_bytes)
    if path.is_dir():
        with (path / "steps.csv").open("w") as f:
            writer = csv.writer(f, lineterminator="\n")
            budget = {} if stock_bytes is None else {"stock_bytes": stock_bytes}
            writer.writerow([*INFO, *budget, *STEP])
            for key, trial in groups.items():
                for row in trial:
                    writer.writerow([*key, *budget.values(), *(row[name] for name in STEP)])
        (path / "summary.md").write_text(table)
    return table


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("input", type=Path)
    print(report(parser.parse_args().input))
