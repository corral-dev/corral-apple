#!/usr/bin/env python3
"""Unit tests for mac_verify.py scenario validators."""

import importlib.util
import unittest
from pathlib import Path

SOURCE = Path(__file__).resolve().parent / "mac_verify.py"
SPEC = importlib.util.spec_from_file_location("mac_verify", SOURCE)
MOD = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(MOD)


class MacVerifyValidatorTests(unittest.TestCase):
    def test_cold_chat_passes_clean_geometry(self):
        sample = [{
            "width": 900,
            "scale": 1.0,
            "retainedItems": 80,
            "blank": False,
            "overflowRows": 0,
            "emptyGlyphRows": 0,
            "wrongMessageRanges": 0,
            "overlappingRows": 0,
            "earlierRowsRevealed": True,
            "consecutiveEarlierLoads": 3,
            "earlierGeometry": {"blank": False, "overflowRows": 0, "emptyGlyphRows": 0, "wrongMessageRanges": 0, "overlappingRows": 0},
            "finalHistoryGeometry": {"blank": False, "overflowRows": 0, "emptyGlyphRows": 0, "wrongMessageRanges": 0, "overlappingRows": 0},
        }]
        errors, _ = MOD.validate_cold_chat(sample, {})
        self.assertEqual(errors, [])

    def test_cold_chat_catches_blank_and_overlap(self):
        sample = [{
            "width": 900,
            "scale": 1.0,
            "retainedItems": 400,
            "blank": False,
            "overflowRows": 1,
            "earlierRowsRevealed": False,
            "earlierGeometry": {"blank": True, "overlappingRows": 2},
        }]
        errors, _ = MOD.validate_cold_chat(sample, {})
        joined = "\n".join(errors)
        self.assertIn("overflowRows=1", joined)
        self.assertIn("earlierRowsRevealed is false", joined)
        self.assertIn("blank viewport detected", joined)
        self.assertIn("overlappingRows=2", joined)

    def test_media_cancel_validator(self):
        ok_data = {
            "cancelledBeforeReady": True,
            "activeBeforeCancellation": True,
            "revisitedSameSource": True,
            "unpairedCacheRemoved": True,
        }
        self.assertEqual(MOD.validate_media_cancel(ok_data, {})[0], [])
        bad_data = {**ok_data, "revisitedSameSource": False}
        self.assertEqual(len(MOD.validate_media_cancel(bad_data, {})[0]), 1)

    def test_sidebar_selection_script_scenario_registered_and_parses_results(self):
        import subprocess
        from unittest.mock import patch

        self.assertIn("sidebar-selection", MOD.SCENARIOS)
        spec = MOD.SCENARIOS["sidebar-selection"]
        self.assertTrue(Path(spec["script"]).is_file())

        ok_proc = subprocess.CompletedProcess(
            ["python3", str(spec["script"])],
            0,
            stdout="PASS initial current session\nPASS unselected emphasis suppressed\n",
            stderr="",
        )
        with patch.object(MOD.subprocess, "run", return_value=ok_proc):
            res = MOD.run_scenario("sidebar-selection", Path("/nonexistent/Corral.app"), 30, False, False)
        self.assertTrue(res["ok"])
        self.assertEqual(res["cases"], 2)
        self.assertEqual(res["errors"], [])

        fail_proc = subprocess.CompletedProcess(
            ["python3", str(spec["script"])],
            1,
            stdout="",
            stderr="Fatal error: Pine-green regression",
        )
        with patch.object(MOD.subprocess, "run", return_value=fail_proc):
            res = MOD.run_scenario("sidebar-selection", Path("/nonexistent/Corral.app"), 30, False, False)
        self.assertFalse(res["ok"])
        self.assertTrue(any("Pine-green regression" in err for err in res["errors"]))


    def test_runtime_log_exception_gate_detects_swallowed_exceptions(self):
        import subprocess
        from unittest.mock import patch

        fake_log = subprocess.CompletedProcess(
            ["/usr/bin/log"],
            0,
            stdout="2026-12-27 13:16:20 Corral: NSInternalInconsistencyException NSEvent.m:3861\n",
            stderr="",
        )
        errors = []
        with patch.object(MOD.subprocess, "run", return_value=fake_log):
            MOD._check_runtime_log_exceptions([12345], 1000.0, errors)
        self.assertTrue(any("NSInternalInconsistencyException" in e for e in errors))

        clean_log = subprocess.CompletedProcess(["/usr/bin/log"], 0, stdout="normal startup\n", stderr="")
        clean_errors = []
        with patch.object(MOD.subprocess, "run", return_value=clean_log):
            MOD._check_runtime_log_exceptions([12345], 1000.0, clean_errors)
        self.assertEqual(clean_errors, [])

if __name__ == "__main__":
    unittest.main()
