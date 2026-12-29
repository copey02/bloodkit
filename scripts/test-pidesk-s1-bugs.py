#!/usr/bin/env python3
"""Regression tests for bk lint and the iOS SDK check. No build or simulator required."""
import json
from pathlib import Path
import subprocess
import sys
import unittest

sys.dont_write_bytecode = True
import diagnostics


class CliTests(unittest.TestCase):
    def test_spanless_lint(self):
        # From blood 0.0.25 --json. An expression id is not a source line.
        item = {
            "rule": "empty_catch_swallow", "tier": "correctness", "severity": "warning",
            "def_name": "bloodkit.ctx_pop_surface_and_present", "site": {"kind": "expr", "id": 230},
            "message": "`catch` arm silently swallows failure by returning `()`",
            "suggestion": "propagate with `?`, re-fail, log/handle explicitly, or return a meaningful fallback",
            "fixable": False,
        }
        found, = json.loads(json.dumps(list(diagnostics.blood({"findings": [item]}, "blood.lint"))))
        self.assertEqual(found["def"], item["def_name"])
        self.assertEqual(found["site"], item["site"])
        self.assertIsNone(found["line"])
        self.assertEqual(found["fix"], item["suggestion"])
        item.update(span=None, site={"file": "a.blood", "line": 4, "col": 6})
        found, = diagnostics.blood({"findings": [item]}, "blood.lint")
        self.assertEqual((found["file"], found["line"], found["column"]), ("a.blood", 4, 6))

    def test_sdk_floor(self):
        cli = (Path(__file__).resolve().parents[1] / "bin/bk").read_text()
        check = cli[cli.index("clang_check()"):cli.index("clang_result()")]
        script = check + """
        xcrun() {
            if [[ $3 == --show-sdk-version ]]; then echo "$version_stub"; else echo "$2 $3"; fi
        }
        version_stub=$2
        clang_check "$1" -min host.m
        """
        for sdk in ("macosx", "iphoneos", "iphonesimulator"):
            for version in ("26.4", "27.0", "27.1", "27.2", "28.0"):
                with self.subTest(sdk=sdk, version=version):
                    run = subprocess.run(["/bin/bash", "-c", script, "check", sdk, version],
                                         capture_output=True, text=True)
                    if sdk != "macosx" and version in ("26.4", "27.0"):
                        self.assertEqual(run.returncode, 1)
                        self.assertIn(f"iOS check needs the iOS 27.1 SDK or newer; found {version}", run.stderr)
                        self.assertFalse(run.stdout)
                    else:
                        self.assertEqual(run.returncode, 0)
                        self.assertEqual(run.stdout.splitlines(), [sdk + " clang"] * 7)


if __name__ == "__main__":
    unittest.main()
