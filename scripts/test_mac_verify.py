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


if __name__ == "__main__":
    unittest.main()
