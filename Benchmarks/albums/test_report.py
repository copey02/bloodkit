"""Run without Metal or a simulator using python3 -B Benchmarks/albums/test_report.py."""
from itertools import product
from pathlib import Path
import tempfile
import unittest

from report import POLICIES, STEP, parse, read_trial, summary, validate


def trial(side=256, policy="stock"):
    limit = 320 if policy == "retain" else 256 if side == 128 else 244
    rows = []
    prior = 0
    for index in range(12):
        forward, back = index < 10, index == 11
        reload = back and policy == "stock"
        visible = 32
        visited = min(320, (index + 1) * visible)
        entries = min(visited, limit)
        replies = 32 if forward or reload else 0
        row = dict(phase="forward" if forward else "return" if back else "warm",
                   target=index * visible if forward else 0 if back else 240,
                   width=1100, height=700, scale=1, frames=2, visible=visible, visited=visited,
                   requests=replies, replies=replies, canceled=0, late=0, evicted=prior + replies - entries,
                   peak_pending=replies, entries=entries, first_loads=2 if reload else 1,
                   base_pixels=entries * side**2, pool_bytes=entries * (87380 if side == 128 else 349524),
                   elapsed_ms=index + 1, hits=32, hit_us=10, misses=replies, miss_us=replies, reply_us=replies)
        rows.append(parse(row))
        prior = entries
    return rows


class CheckResults(unittest.TestCase):
    def test_matrix_and_percentiles(self):
        data = {("mac", s, 1, p): trial(s, p) for s, p in product((128, 256), POLICIES)}
        self.assertIn("6.00 / 10.00 | 11.00 | 12.00 | 32", summary(data, ["mac"], 1))
        with self.assertRaisesRegex(ValueError, "viewport"):
            data["mac", 128, 1, "stock"][1]["width"] += 1
            summary(data, ["mac"], 1)
        del data["mac", 128, 1, "stock"]
        with self.assertRaisesRegex(ValueError, "trial set"):
            summary(data, ["mac"], 1)

    def test_overscan_and_late_completion(self):
        rows = trial()
        rows[-1].update(requests=40, misses=40, peak_pending=40, canceled=8, late=2)
        validate(rows, 256, "stock")
        rows[-1].update(replies=0, evicted=0, canceled=40)
        with self.assertRaisesRegex(ValueError, "visible reloads"):
            validate(rows, 256, "stock")

    def test_reject_broken_samples(self):
        for i, changes in [(3, {"target": 0}), (0, {"visited": 31}), (1, {"entries": 63}),
                           (2, {"base_pixels": 5}), (4, {"pool_bytes": 4}), (5, {"peak_pending": 0}),
                           (6, {"late": 1}), (7, {"replies": 31}), (-2, {"evicted": 1}),
                           (-1, {"first_loads": 1}), (-1, {"phase": "warm"})]:
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                rows = trial()
                rows[i].update(changes)
                validate(rows, 256, "stock")
        with self.assertRaises(ValueError):
            validate(trial()[:-1], 256, "stock")
        for bad in ["nan", "inf", "-1"]:
            with self.subTest(bad=bad), self.assertRaises(ValueError):
                parse(dict(trial()[0], elapsed_ms=bad))

    def test_incomplete_native_log(self):
        with tempfile.TemporaryDirectory() as temp:
            path = Path(temp) / "incomplete.log"
            path.write_text(",".join(STEP) + "\nALBUM_FAIL wrong texture\n")
            with self.assertRaisesRegex(ValueError, "completion"):
                read_trial(path)


if __name__ == "__main__":
    unittest.main()
