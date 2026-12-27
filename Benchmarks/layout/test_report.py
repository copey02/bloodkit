"""Run without Metal or a build using python3 -B Benchmarks/layout/test_report.py."""
import json
from pathlib import Path
import tempfile
import unittest

from report import FIELDS, PHASES, REAL, SCENARIOS, percentile, read_trial, report, slowest_mean, stats, summarize, table, validate


def row(phase, width, ms=1.0, **values):
    split = width == 820
    return dict(dict(frame=0, phase=phase, width=width, offset=0.0, first_row=0, end_row=0, content_h=0.0, passes=1, owes_frame=0,
                     presents=2 if split else 1, drawn_width=width, glyphs=9, encode_ms=0.1, gpu_ms=1.0, wait_ms=2.0,
                     frame_ms=ms), **values)


def trial(scenario):
    if scenario == "form_resize_200":
        rows = [row("warmup", 800, content_h=100.0) for _ in range(20)]
        rows += [row("narrow", 800 - round(440 * i / 60)) for i in range(1, 61)]
        rows += [row("widen", 800 - round(440 * (60 - i + 0.5) / 60)) for i in range(1, 61)]
        for r in rows:
            r["content_h"] = 9000.0 - r["width"]
    elif scenario == "mixed_rows_100k":
        rows = [row("warmup", 800) for _ in range(20)]
        offset = 0.0
        for i in range(1, 121):
            offset = offset + 48.0 if i % 6 else (i // 6 * 37 % 100) * 40_000.0
            first = int(offset / 44)
            rows.append(row("steady" if i % 6 else "jump", 800, offset=offset, first_row=first, end_row=first + 18))
    else:
        rows = [row("warmup", 390) for _ in range(20)]
        for i in range(1, 61):
            visible = dict(first_row=i * 60 - 1, end_row=i * 60 + 8)
            rows.append(row("prepare", 390 if i % 2 else 820, 500.0, **visible))
            rows.append(row("unfold", 820, 9.0, **visible) if i % 2 else row("fold", 390, 2.0, **visible))
    for i, r in enumerate(rows):
        r["frame"] = i
    return rows


def write(path, rows, end="LAYOUT_PASS\n"):
    lines = [",".join(FIELDS)]
    for r in rows:
        lines.append(",".join(str(PHASES.index(r[k]) if k == "phase" else r[k]) for k in FIELDS))
    path.write_text("\n".join(lines) + "\n" + end)


class CheckStatistics(unittest.TestCase):
    def test_percentiles(self):
        values = list(range(200, 0, -1))
        self.assertEqual([percentile(values, p) for p in (50, 95, 99)], [101, 191, 199])
        self.assertEqual(percentile([7], 99), 7)
        self.assertEqual(percentile([1, 2], 50), 2)

    def test_slowest_one_percent(self):
        self.assertEqual(slowest_mean(list(range(1, 201))), 199.5)
        # Rounded up, so a short run still has one frame, and 120 frames have two
        self.assertEqual(slowest_mean([1, 5, 3]), 5)
        self.assertEqual(slowest_mean(list(range(1, 121))), 119.5)
        self.assertEqual(slowest_mean(list(range(1, 601))), 597.5)

    def test_budgets_count_only_frames_over_them(self):
        s = stats([1.0, 1000 / 120, 8.34, 1000 / 60, 16.68, 40.0])
        self.assertEqual((s["over_8_33_ms"], s["over_16_67_ms"], s["max_ms"], s["frames"]), (4, 2, 40.0, 6))

    def test_reject_missing_times(self):
        for values in ([], [1.0, float("nan")], [0.0], [-1.0]):
            with self.subTest(values=values), self.assertRaises(ValueError):
                stats(values)


class CheckTrials(unittest.TestCase):
    def test_all_scenarios_leave_out_unmeasured_frames(self):
        for scenario, phases in SCENARIOS.items():
            self.assertEqual(len(validate(trial(scenario), scenario)), sum(phases.values()))
        result = summarize({"duo_width_flip": [trial("duo_width_flip")] * 2})["duo_width_flip"]
        self.assertEqual((result["all"]["frames"], result["all"]["max_ms"]), (120, 9.0))
        self.assertEqual((result["phases"]["fold"]["p99_ms"], result["phases"]["unfold"]["over_8_33_ms"]), (2.0, 60))
        self.assertIn("| – unfold | 60 | 9.00 | 9.00 | 9.00 | 9.00 | 9.00 | 60 | 0 |", table({"duo_width_flip": result}))

    def test_reject_frozen_viewport_despite_changing_offsets(self):
        for scenario in ("mixed_rows_100k", "duo_width_flip"):
            with self.subTest(scenario=scenario), self.assertRaisesRegex(ValueError, "jump|viewport"):
                rows = trial(scenario)
                for r in rows:
                    r.update(offset=48.0 * r["frame"], first_row=59, end_row=68)
                validate(rows, scenario)

    def test_count_only_requests_from_measured_transitions(self):
        rows = trial("duo_width_flip")
        for i in (0, 21, 23):
            rows[i]["owes_frame"] = 1
        result = summarize({"duo_width_flip": [rows, rows]})
        self.assertEqual(result["duo_width_flip"]["wants_frame"], 4)
        self.assertIn("4 of 120", table(result))

    def test_reject_broken_frames(self):
        for scenario, i, changes in [
            ("form_resize_200", 25, {"frame": 3}), ("form_resize_200", 5, {"phase": "narrow"}),
            ("form_resize_200", 30, {"content_h": 1.0}), ("form_resize_200", 31, {"width": 793, "drawn_width": 793}),
            ("mixed_rows_100k", 40, {"offset": 48.0}), ("mixed_rows_100k", 41, {"glyphs": 0}),
            ("mixed_rows_100k", 42, {"presents": 0}), ("duo_width_flip", 21, {"presents": 1}),
            ("mixed_rows_100k", 25, {"first_row": 42, "end_row": 60}),
            ("mixed_rows_100k", 37, {"first_row": 33636, "end_row": 33654}),
            ("duo_width_flip", 22, {"first_row": 59, "end_row": 68}),
            ("duo_width_flip", 22, {"first_row": 121, "end_row": 130}),
            ("duo_width_flip", 23, {"end_row": 120}),
            ("duo_width_flip", 20, {"owes_frame": 1}), ("duo_width_flip", 23, {"drawn_width": 320}),
        ]:
            with self.subTest(scenario=scenario, changes=changes), self.assertRaises(ValueError):
                rows = trial(scenario)
                rows[i].update(changes)
                validate(rows, scenario)

    def test_files(self):
        with tempfile.TemporaryDirectory() as temp:
            out = Path(temp)
            path = out / "form_resize_200-1.csv"
            (out / "run.json").write_text(json.dumps(dict(scenarios=["form_resize_200"], runs=1)))
            write(path, trial("form_resize_200"))
            self.assertEqual({type(read_trial(path)[0][k]) for k in REAL}, {float})
            self.assertEqual(report(out), (out / "summary.md").read_text())
            saved = json.loads((out / "results.json").read_text())
            self.assertEqual(saved["scenarios"]["form_resize_200"]["all"]["frames"], 120)
            write(path, trial("form_resize_200"), end="")
            with self.assertRaisesRegex(ValueError, "completion"):
                read_trial(path)


if __name__ == "__main__":
    unittest.main()
