"""Small deterministic checks for the reductions used in RESULTS.md."""
from itertools import product
import unittest

from metrics import measurements
from reference import CASES, command, verify
from run import cli, coverage


def trial():
    # Two 2-drag batches. The middle observations deliberately straddle two distinct waits.
    frames, inputs, marks = [], [], []
    for i, release in enumerate(("join", "deadline")):
        t = 100 + i / 60
        marks.append(["tick", t, t - 1 / 60, t])
        for delay in (0.016, 0.001):
            inputs.append(dict(frame=i, scheduled=t - delay, produced=t - delay, injected=t - delay))
            marks.append(["hold", t - delay, t - delay, 0])
        marks.append([release, t - 0.0005, 4, 0])
        frames.append(dict(first=i * 2, count=2, polled=t, begin=t, prepared=t + 0.00002,
                           acquire_start=t + 0.00003, acquired=t + 0.0001, submit=t + 0.0002, committed=t + 0.0003,
                           returned=t + 0.0004, gpu_start=t + 0.0003, gpu_end=t + 0.001, presented=t + 0.010,
                           path=0, acquire_ms=0.1, acquire_cpu_ms=0.023, retire_ms=0.0))
    warm = [[99 + i / 60, 99 + (i + 1) / 60] for i in range(8)]
    screen = {"visible": 1, "max_drawables": 3}
    return dict(count=4, before=screen, after=screen.copy(), requested_drawables=0, period=1 / 60, warm=warm,
                workload="drag", event_kind=4, inputs=inputs, frames=frames, trace=True,
                marks=sorted(marks, key=lambda m: m[1]))


class Measurements(unittest.TestCase):
    def test_reference_matrix_keeps_failed_or_missing_runs_out(self):
        rows = []
        for label in CASES:
            args = cli(command(label))
            for hz, pool, phase, rep in product(args.hz, args.drawables, range(args.phases), range(1, args.runs + 1)):
                drawable = not args.plain and args.workload != "wheel"
                row = dict(case=label, hz=hz, requested_drawables=pool, max_drawables=pool or 3,
                           run=rep, phase=phase / args.phases, trace=not args.plain, source=args.source,
                           workload=args.workload, poll=args.poll, present_hz=args.present_hz, count=args.count,
                           frames=args.count, empty=0, inputs=args.count, superseded=0,
                           visible=args.count if drawable else "", dropped=0, unknown=0,
                           empty_visible=0, empty_dropped=0, empty_unknown=0)
                rows.append({k: str(v) for k, v in row.items()})
        self.assertEqual((len(rows), sum(int(r["inputs"]) for r in rows)), (288, 22464))
        verify(rows)
        for changed in (rows[1:], rows + [rows[0]], [dict(rows[0], source="queued"), *rows[1:]],
                        [dict(rows[0], visible=0), *rows[1:]], [dict(rows[0], frames=1), *rows[1:]],
                        [dict(rows[0], empty_unknown=1), *rows[1:]]):
            with self.assertRaises(ValueError):
                verify(changed)

    def test_both_middle_observations_and_last_drag_in_a_batch(self):
        stats, batches = measurements(trial())
        self.assertAlmostEqual(stats["lower_ms"], 1.4)
        self.assertAlmostEqual(stats["upper_ms"], 16.4)
        self.assertAlmostEqual(stats["median_ms"], 8.9)
        self.assertAlmostEqual(stats["present_ms"], 11)
        self.assertAlmostEqual(stats["wait_ms"], 0.07)
        self.assertAlmostEqual(stats["wait_cpu_ms"], 0.023)
        self.assertEqual(stats["slow_count"], 0)
        self.assertIsNone(stats["first_stall"])
        self.assertAlmostEqual(stats["to_acquire_ms"], 1.1)
        self.assertAlmostEqual(stats["to_commit_ms"], 1.3)
        self.assertEqual((stats["superseded"], stats["visible"]), (2, 2))
        self.assertEqual([b["release"] for b in batches], ["join", "deadline"])

    def test_pool_limit_and_thread_clock_are_checked(self):
        sample = trial()
        sample["requested_drawables"] = 2
        with self.assertRaisesRegex(ValueError, "drawable pool"):
            measurements(sample)
        sample["requested_drawables"] = 3
        sample["frames"][1]["acquire_cpu_ms"] = -1
        with self.assertRaisesRegex(ValueError, "CPU time"):
            measurements(sample)

    def test_first_sustained_wait_counts_frames_from_zero(self):
        sample = trial()
        for i in range(1, 6):
            frame = sample["frames"][-1].copy()
            for key in ("polled", "begin", "prepared", "acquire_start", "acquired", "submit",
                        "committed", "returned", "gpu_start", "gpu_end", "presented"):
                frame[key] += 0.030
            frame.update(first=4, count=0)
            sample["frames"].append(frame)
        for idx in (1, 3, 4, 5):
            frame = sample["frames"][idx]
            for key in ("acquired", "submit", "committed", "returned", "gpu_start", "gpu_end", "presented"):
                frame[key] += 0.015
        stats, _ = measurements(sample)
        self.assertEqual((stats["first_stall"], stats["slow_count"]), (3, 4))
        self.assertAlmostEqual(stats["slow_wait_ms"], 15.07)
        self.assertAlmostEqual(stats["slow_cpu_ms"], 0.023)

    def test_missing_is_different_from_a_dropped_drawable(self):
        sample = trial()
        sample["frames"][0]["presented"] = 0
        sample["frames"][1]["presented"] = None
        stats, _ = measurements(sample)
        self.assertEqual((stats["unknown"], stats["dropped"], stats["visible"]), (1, 1, 0))
        self.assertEqual(coverage(stats), "0/1/1")
        self.assertIsNone(stats["present_ms"])

    def test_empty_frame_outcomes_do_not_dilute_coverage(self):
        for shown, key in ((100.05, "visible"), (0, "dropped"), (None, "unknown")):
            with self.subTest(outcome=key):
                sample = trial()
                f = sample["frames"][-1].copy()
                for field in ("polled", "begin", "prepared", "acquire_start", "acquired", "submit",
                              "committed", "returned", "gpu_start", "gpu_end"):
                    f[field] += 0.02
                f.update(first=4, count=0, presented=shown)
                sample["frames"].append(f)
                stats, _ = measurements(sample)
                self.assertEqual(coverage(stats), "2/0/0")
                self.assertEqual(stats["empty_" + key], 1)
                self.assertAlmostEqual(stats["present_ms"], 11)

    def test_unrelated_mouse_event_cannot_claim_a_join(self):
        sample = trial()
        next(m for m in sample["marks"] if m[0] == "join")[2] = 1
        with self.assertRaisesRegex(ValueError, "unrelated input"):
            measurements(sample)

    def test_plain_control_never_claims_display_numbers(self):
        sample = trial()
        sample.update(trace=False, marks=[])
        stats, _ = measurements(sample)
        self.assertAlmostEqual(stats["link_hz"], 60)
        self.assertIsNone(stats["active_hz"])
        self.assertIsNone(stats["unknown"])
        self.assertIsNone(stats["present_ms"])
        self.assertAlmostEqual(stats["p95_ms"], 16.4)

    def test_wheel_step_surfaces_have_no_drawable_or_display_sample(self):
        sample = trial()
        sample["workload"] = "wheel"
        for frame in sample["frames"]:
            frame.update(path=1, acquired=0, acquire_start=0, presented=None)
        sample["marks"] = [m for m in sample["marks"] if m[0] != "tick"]
        stats, rows = measurements(sample)
        for key in ("dropped", "unknown", "visible", "wait_ms", "present_ms", "to_acquire_ms", "active_hz"):
            self.assertIsNone(stats[key])
        self.assertAlmostEqual(stats["to_commit_ms"], 1.3)
        self.assertIsNone(rows[0]["wait_ms"])
        self.assertEqual(rows[0]["path"], "step")

    def test_rejects_misrouted_input_and_changed_screens(self):
        for field in ("frame", "path", "display", "commit", "admission", "clock", "acquire", "link"):
            with self.subTest(field=field):
                sample = trial()
                if field == "frame":
                    sample["inputs"][0]["frame"] = 1
                elif field == "path":
                    sample["frames"][0]["path"] = 1
                elif field == "display":
                    sample["after"] = {"id": 1}
                elif field == "commit":
                    sample["frames"][0]["committed"] = 0
                elif field == "admission":
                    sample["marks"] = [m for m in sample["marks"] if m[0] != "hold"]
                elif field == "clock":
                    sample["inputs"][2]["injected"] = sample["inputs"][0]["injected"]
                elif field == "acquire":
                    sample["frames"][0]["acquired"] = 100.5
                else:
                    sample["warm"] = []
                with self.assertRaises(ValueError):
                    measurements(sample)


if __name__ == "__main__":
    unittest.main()
