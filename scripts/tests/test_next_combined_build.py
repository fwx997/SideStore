import sys
from pathlib import Path
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from next_combined_build import latest_catalog_build, next_build_number


class CombinedBuildNumberTests(unittest.TestCase):
    def test_one_time_patch_returns_to_next_whole_sequence(self):
        self.assertEqual(next_build_number("20261129.97.2", "20261129"), "20261129.98")
        self.assertEqual(next_build_number("20261129.98", "20261129"), "20261129.99")
        self.assertEqual(next_build_number("20261129.99", "20261129"), "20261129.100")

    def test_new_day_keeps_sequence_and_old_clock_cannot_downgrade(self):
        self.assertEqual(next_build_number("20261129.97.2", "20261130"), "20261130.98")
        self.assertEqual(next_build_number("20261129.97.2", "20261128"), "20261129.98")

    def test_invalid_published_build_is_not_silently_replaced(self):
        for value in ("97.2", "20261129", "20261329.97", "20261129.97.2.1"):
            with self.assertRaises(ValueError): next_build_number(value, "20261129")

    def test_catalog_uses_host_and_highest_numeric_build(self):
        source = {"apps": [{"bundleIdentifier": "other", "buildVersion": "20261129.999"},
                           {"bundleIdentifier": "com.kdt.livecontainer", "buildVersion": "20261129.97",
                            "versions": [{"buildVersion": "20261129.97.2"}, {"buildVersion": "invalid"}]}]}
        self.assertEqual(next_build_number(latest_catalog_build(source), "20261129"), "20261129.98")
        with self.assertRaises(ValueError): latest_catalog_build({"apps": []})


if __name__ == "__main__": unittest.main()
