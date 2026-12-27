"""Summaries for an ordered 120 Hz input stream. Times are in ms except raw monotonic seconds."""
from collections import Counter
from math import isfinite
from statistics import median


def quantile(values, q):
    # Match feedStream's sorted [count * q], including the upper of the two central values.
    return sorted(values)[int(len(values) * q)] if values else None


def midpoint(values):
    return median(values) if values else None


def check(ok, message):
    if not ok:
        raise ValueError(message)


def measurements(run):
    events, frames, marks = run["inputs"], run["frames"], run["marks"]
    probe = run["trace"]
    step = run["workload"] == "wheel"
    drawable = probe and not step
    check(len(events) == run["count"] and len(events) >= 2, "wrong input count")
    check(run["before"] == run["after"] and run["before"]["visible"], "window hidden or display changed")
    pool = run["before"]["max_drawables"]
    check(not run["requested_drawables"] or pool == run["requested_drawables"], "wrong drawable pool")
    warm = [target - stamp for stamp, target in run["warm"] if 0.002 < target - stamp < 0.05]
    check(len(warm) >= 3, "no live window link in warm-up")
    for key in ("injected", "scheduled", "produced"):
        check(all(a[key] < b[key] for a, b in zip(events, events[1:])), "non-monotonic " + key)
    groups = Counter(m[0] for m in marks)
    if probe:
        check(groups["hold"] + groups["admit"] == len(events), "missing admission marks")
        check(all(a[1] <= b[1] for a, b in zip(marks, marks[1:])), "non-monotonic host trace")
        check(all(m[2] == run["event_kind"] for m in marks if m[0] == "join"), "unrelated input released a hold")
    # AppKit can sleep the link between cheap wheel frames. The warm sample is always available.
    periods = [m[3] - m[2] for m in marks if m[0] == "tick" and m[3] > m[2]]
    stamps = [m[2] for m in marks if m[0] == "tick"]
    gaps = [b - a for a, b in zip(stamps, stamps[1:]) if b > a]
    cpu, post_delay, dispatch_delay, age, oldest, newest = [], [], [], [], [], []
    presented, gpu, acquire, retire = [], [], [], []
    waits, thread_cpu, to_acquire, to_commit = [], [], [], []
    slow, consecutive, first_stall = [], 0, None
    n = gpu_missing = empty = 0
    outcomes, empty_outcomes = Counter(), Counter()
    display_gaps, previous_shown = [], None
    release = Counter()
    joined, deadline, by_frame = [], [], []
    previous_end = 0.0
    mark_idx = 0
    for i, frame in enumerate(frames):
        first, size = frame["first"], frame["count"]
        check(first == n and 0 <= size <= len(events) - first, "bad frame membership")
        poll, end = frame["polled"], frame["returned"]
        check(previous_end <= poll <= frame["begin"] <= frame["prepared"] <= end, "non-monotonic frame time")
        check(frame["path"] == int(step), "unexpected presentation path")
        if not step:
            acquire.append(frame["acquire_ms"])
        retire.append(frame["retire_ms"])
        member = events[first:first + size]
        for event in member:
            check(event["frame"] == i and event["produced"] <= event["injected"] <= poll, "misattributed input")
            cpu.append((end - event["injected"]) * 1000)
            age.append((poll - event["injected"]) * 1000)
            post_delay.append((event["injected"] - event["scheduled"]) * 1000)
            dispatch_delay.append((event["injected"] - event["produced"]) * 1000)
        if size:
            oldest.append(cpu[first])
            newest.append(cpu[-1])
        else:
            empty += 1
        # A release may be followed by more input within the same poll. Keep the marks in the raw file.
        causes = []
        while mark_idx < len(marks) and marks[mark_idx][1] <= poll:
            kind = marks[mark_idx][0]
            if kind in ("join", "deadline"):
                causes.append(kind)
            mark_idx += 1
        cause = causes[-1] if causes else "other"
        if size and probe:
            release[cause] += 1
            if cause == "join":
                joined.append(cpu[-1])
            elif cause == "deadline":
                deadline.append(cpu[-1])
        visible = acquired = committed = wait = outcome = wait_cpu = None
        if probe:
            check(frame["prepared"] <= frame["submit"] <= frame["committed"] <= end, "missing submit")
            if size:
                committed = (frame["committed"] - member[-1]["injected"]) * 1000
                to_commit.append(committed)
            if not frame["gpu_end"] or not frame["gpu_start"]:
                gpu_missing += 1
            else:
                check(frame["gpu_end"] >= frame["gpu_start"] > 0, "invalid GPU interval")
                gpu.append((frame["gpu_end"] - frame["gpu_start"]) * 1000)
        if drawable:
            check(frame["prepared"] <= frame["acquire_start"] <= frame["acquired"] <= frame["submit"],
                  "missing drawable acquisition")
            wait = (frame["acquired"] - frame["acquire_start"]) * 1000
            waits.append(wait)
            wait_cpu = frame["acquire_cpu_ms"]
            check(isfinite(wait_cpu) and wait_cpu >= 0, "invalid acquisition CPU time")
            thread_cpu.append(wait_cpu)
            # The 12 ms cutoff separates the long 60 Hz waits from one 120 Hz interval.
            # Report the first run of three to avoid calling a lone scheduling hiccup a stall.
            if wait >= 12:
                slow.append((wait, wait_cpu))
                consecutive += 1
                if first_stall is None and consecutive == 3:
                    first_stall = i - 2
            else:
                consecutive = 0
            if size:
                acquired = (frame["acquired"] - member[-1]["injected"]) * 1000
                to_acquire.append(acquired)
            shown = frame["presented"]
            outcome = "unknown" if shown is None else "dropped" if shown == 0 else "visible"
            counts = outcomes if size else empty_outcomes
            counts[outcome] += 1
            if shown:
                check(isfinite(shown) and shown >= frame["submit"], "invalid presentation timestamp")
                if previous_shown:
                    check(shown > previous_shown, "out-of-order presentations")
                    display_gaps.append((shown - previous_shown) * 1000)
                if size:
                    visible = (shown - member[-1]["injected"]) * 1000
                    presented.append(visible)
            previous_shown = shown
        by_frame.append(dict(frame=i, first=first, count=size, release=cause if probe else None,
                             path="step" if step else "drawable",
                             oldest_ms=cpu[first] if size else None, newest_ms=cpu[-1] if size else None,
                             outcome=outcome, present_ms=visible, draw_ms=(end - frame["begin"]) * 1000,
                             prepare_ms=(frame["prepared"] - frame["begin"]) * 1000,
                             acquire_ms=acquire[-1] if acquire else None, wait_ms=wait, wait_cpu_ms=wait_cpu,
                             to_acquire_ms=acquired, to_commit_ms=committed,
                             retire_ms=retire[-1] if probe else None))
        n += size
        previous_end = end
    check(n == len(events), "input missing from batches")
    ordered = sorted(cpu)
    result = dict(
        inputs=n, frames=len(frames), empty=empty, superseded=n - (len(frames) - empty), max_drawables=pool,
        lower_ms=ordered[(n - 1) // 2], upper_ms=ordered[n // 2], median_ms=median(cpu),
        p95_ms=quantile(cpu, 0.95), dequeue_ms=median(age), oldest_ms=median(oldest), newest_ms=median(newest),
        post_p95_ms=quantile(post_delay, 0.95), dispatch_p95_ms=quantile(dispatch_delay, 0.95),
        draw_ms=median(f["draw_ms"] for f in by_frame), acquire_p95_ms=quantile(acquire, 0.95),
        input_hz=(n - 1) / (events[-1]["injected"] - events[0]["injected"]),
        producer_hz=(n - 1) / (events[-1]["produced"] - events[0]["produced"]),
        period_ms=run["period"] * 1000, link_hz=1 / median(warm),
        active_hz=1 / median(periods) if periods else None,
        tick_hz=1 / median(gaps) if gaps else None, ticks=len(stamps) if probe else None,
        held=groups["hold"] if probe else None, arms=groups["arm"] if probe else None,
        joins=release["join"] if probe else None, deadlines=release["deadline"] if probe else None,
        join_ms=midpoint(joined), deadline_ms=midpoint(deadline), retire_p95_ms=quantile(retire, 0.95) if probe else None,
        wait_ms=midpoint(waits), wait_p95_ms=quantile(waits, 0.95), to_acquire_ms=midpoint(to_acquire),
        wait_cpu_ms=midpoint(thread_cpu), slow_count=len(slow) if drawable else None, first_stall=first_stall,
        slow_wait_ms=midpoint([wall for wall, _ in slow]), slow_cpu_ms=midpoint([cpu for _, cpu in slow]),
        to_commit_ms=midpoint(to_commit), gpu_ms=midpoint(gpu), gpu_missing=gpu_missing if probe else None,
        present_ms=midpoint(presented), present_p95_ms=quantile(presented, 0.95),
        display_gap_ms=midpoint(display_gaps),
    )
    for kind in ("visible", "dropped", "unknown"):
        result[kind] = outcomes[kind] if drawable else None
        result["empty_" + kind] = empty_outcomes[kind] if drawable else None
    return result, by_frame
