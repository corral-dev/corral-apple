#!/usr/bin/env python3
import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import ios_verify  # noqa: E402


class IOSVerifyTests(unittest.TestCase):
    def test_select_scenarios_maps_shared_composer_to_layout_and_mac_verify(self) -> None:
        scenarios, requires_mac = ios_verify.select_scenarios_for_files(
            ["Shared/UI/Composer/ComposerBar.swift"]
        )
        self.assertEqual(scenarios, ["layout"])
        self.assertTrue(requires_mac)

    def test_select_scenarios_maps_ios_session_list_only_to_layout(self) -> None:
        scenarios, requires_mac = ios_verify.select_scenarios_for_files(
            ["iOS/Views/Sessions/SessionListView.swift"]
        )
        self.assertEqual(scenarios, ["layout"])
        self.assertFalse(requires_mac)

    def test_select_scenarios_ignores_macos_only_edits(self) -> None:
        scenarios, requires_mac = ios_verify.select_scenarios_for_files(
            ["macOS/Sidebar/MacSidebar.swift"]
        )
        self.assertEqual(scenarios, [])
        self.assertFalse(requires_mac)

    def test_parse_executed_tests_counts_pass_and_fail(self) -> None:
        sample = """
Test Case '-[CorralUITests.IOSLayoutContractUITests testSmartSectionHeaderTrailingCountAndStickyVerticalCentering]' passed (8.123 seconds).
Test Case '-[CorralUITests.IOSLayoutContractUITests testComposerModelPopoverOpensUpwardAboveKeyboardObstacle]' failed (4.567 seconds).
"""
        executed, failed, names = ios_verify.parse_executed_tests(sample)
        self.assertEqual(executed, 2)
        self.assertEqual(failed, 1)
        self.assertEqual(len(names), 2)

    def test_validate_receipt_enforces_commit_clean_and_scenarios(self) -> None:
        with tempfile.TemporaryDirectory() as td:
            receipt = Path(td) / "receipt.json"
            receipt.write_text(
                json.dumps(
                    {
                        "commit": "abc123",
                        "dirty": False,
                        "passed": True,
                        "executed_tests": 2,
                        "scenarios": ["layout"],
                    }
                ),
                encoding="utf-8",
            )
            ok, _ = ios_verify.validate_receipt(receipt, "abc123", ["layout"])
            self.assertTrue(ok)

            ok_wrong_sha, _ = ios_verify.validate_receipt(receipt, "def456", ["layout"])
            self.assertFalse(ok_wrong_sha)

            ok_missing_sc, _ = ios_verify.validate_receipt(receipt, "abc123", ["layout", "deletion"])
            self.assertFalse(ok_missing_sc)

            receipt.write_text(
                json.dumps(
                    {
                        "commit": "abc123",
                        "dirty": True,
                        "passed": True,
                        "executed_tests": 2,
                        "scenarios": ["layout"],
                    }
                ),
                encoding="utf-8",
            )
            ok_dirty, _ = ios_verify.validate_receipt(receipt, "abc123", ["layout"])
            self.assertFalse(ok_dirty)


if __name__ == "__main__":
    unittest.main()
