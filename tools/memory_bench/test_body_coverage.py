import unittest

from body_coverage import profile


class BodyCoverage(unittest.TestCase):
    def test_overlapping_effects_and_group_membership(self):
        rows=profile(["BODY 0 5 leaf", "BODY 7 10 binding fields calls",
                      "BODY 9 20 parameter_type fields", "BODY 11 2 leaf",
                      "CUT 877 2", "BODY 0 7 leaf", "CHECKED 2"])
        self.assertEqual(rows["all"], [4, 37])
        self.assertEqual(rows["leaf"], [2, 7])
        self.assertEqual(rows["verified_group"], [2, 15])
        self.assertEqual(rows["verified/fields"], [1, 10])
        self.assertEqual(rows["outside"], [1, 20])
        self.assertEqual(rows["outside/fields"], [1, 20])
        self.assertEqual(rows["reject/binding"], [1, 10])

    def test_cold_capture_alone_is_not_verification(self):
        rows=profile(["BODY 9 23 shape fields", "CUT 37 1", "CHECKED 0"])
        self.assertNotIn("verified_group", rows)
        self.assertEqual(rows["outside"], rows["all"])

    def test_truncated_or_inconsistent_shadow_is_not_success(self):
        for lines in (["BODY 0 9 shape", "CUT 20 1"],
                      ["BODY 0 9 shape", "CUT 20 1", "CHECKED 2"]):
            with self.assertRaises(RuntimeError):
                profile(lines)

    def test_empty_input_is_not_success(self):
        with self.assertRaises(RuntimeError):
            profile(["CUT 0 0"])
