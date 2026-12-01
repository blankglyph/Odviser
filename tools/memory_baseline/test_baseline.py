import copy
from pathlib import Path
import tempfile
import unittest

import run
import verify


class ReviewTests(unittest.TestCase):
    def setUp(self):
        (run.ROOT / "build").mkdir(exist_ok=True)
        directory = tempfile.TemporaryDirectory(dir=run.ROOT / "build")
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.source = self.root / "sample.odin"
        self.source.write_text("use :: proc() {\n    free(p)\n}\n", encoding="utf-8")
        self.case = dict(id="use", file="sample.odin", proc="use", anchor="free(p)",
                         kind="Double_Free", expected="definite", initial="absent")
        self.site = dict(file="sample.odin", procedure="use", line=2)
        self.scope = dict(file="sample.odin", name="use", first=1, last=3)
        self.snapshot = dict(scopes=[self.scope], warnings=[], allocations=[])

    def reviewed(self):
        return run.review(self.snapshot, [self.case], self.root)

    def test_portability_absence_needs_a_unique_indexed_anchor(self):
        case = dict(self.case, checks=[{"rows": "warnings", "where": {"kind": "Use_After_Free"}, "count": 0}])
        self.snapshot["limits"] = {}
        self.assertTrue(verify.review(self.snapshot, [case], self.root)[0]["passed"])
        self.snapshot["limits"]["ordered_allocations"] = [self.site]
        self.assertFalse(verify.review(self.snapshot, [case], self.root)[0]["passed"])
        self.snapshot["limits"].clear()
        self.snapshot["scopes"] = []
        self.assertFalse(verify.review(self.snapshot, [case], self.root)[0]["passed"])
        self.snapshot["scopes"] = [self.scope, self.scope]
        self.assertFalse(verify.review(self.snapshot, [case], self.root)[0]["passed"])

    def test_portability_release_must_follow_allocation_in_the_same_outcome(self):
        allocation = {"kind": "Allocation"}
        release = {"kind": "Release", "site": {"procedure": "caller", "text": "free(p)"}}
        want = {"outcomes": [{"fate": "Released", "steps": [allocation, release]}]}
        def outcome(*steps):
            return {"fate": "Released", "steps": list(steps)}
        self.assertTrue(verify.matches({"outcomes": [outcome(allocation, {"kind": "Return"}, release)]}, want))
        self.assertFalse(verify.matches({"outcomes": [outcome(allocation), outcome(release)]}, want))
        self.assertFalse(verify.matches({"outcomes": [outcome(release, allocation)]}, want))

    def test_absence_requires_an_indexed_unambiguous_site(self):
        self.assertEqual(self.reviewed()["use"]["observed"], "absent")
        self.snapshot["scopes"] = []
        with self.assertRaisesRegex(ValueError, "found 0"):
            self.reviewed()
        self.snapshot["scopes"] = [self.scope]
        self.source.write_text("use :: proc() {\nfree(p)\nfree(p)\n}", encoding="utf-8")
        self.scope["last"] = 4
        with self.assertRaisesRegex(ValueError, "found 2"):
            self.reviewed()

    def test_same_total_can_change_site_or_certainty(self):
        warning = dict(site=self.site, kind="Double_Free", possible=True)
        self.snapshot["warnings"] = [warning]
        self.assertEqual(self.reviewed()["use"]["observed"], "possible")
        warning["possible"] = False
        self.assertEqual(self.reviewed()["use"]["observed"], "definite")
        self.site["procedure"] = "elsewhere"
        self.assertEqual(self.reviewed()["use"]["observed"], "absent")

    def test_indirect_review_keeps_the_open_alternative_and_target_site(self):
        self.case.update(kind="Indirect_Targets", operand="f")
        target = dict(file="impl.odin", procedure="source.f", line=3, column=7)
        row = dict(site=self.site, operand="f", project_targets=[target], reason="Caller_Value")
        self.snapshot["indirect_calls"] = [row]
        self.assertEqual(self.reviewed()["use"]["observed"], "Caller_Value + impl.odin::source.f")
        before = dict(warnings=[], allocations=[], resets=[], indirect_calls=[row])
        after = dict(before, indirect_calls=[dict(row, project_targets=[dict(target, column=8)])])
        self.assertEqual(run.site_diff(before, after)["indirect_calls"]["removed"][0]["row"], row)

    def test_selector_diff_distinguishes_sites_with_equal_fallback_counts(self):
        selector = dict(self.site, column=5, write=True, fallback=True)
        other = dict(selector, column=15, fallback=False)
        before = dict(warnings=[], allocations=[], resets=[], selectors=[selector, other])
        after = dict(before, selectors=[dict(selector, fallback=False), dict(other, fallback=True)])
        diff = run.site_diff(before, after)["selectors"]
        self.assertEqual({(x["row"]["column"], x["row"]["fallback"]) for x in diff["added"]},
                         {(5, False), (15, True)})

    def test_ownership_review_keeps_the_field_flag_and_return_together(self):
        self.case.update(kind="Field_Ownership", field="text", flag="mine", returns=True)
        match = dict(site=self.site, field="text", flag="mine", returns=True, state="Owned")
        self.snapshot["ownership"] = [match, dict(match, state="Borrowed"), dict(match, flag="other", state="Conditional"),
                                      dict(match, returns=False, state="Conditional")]
        self.assertEqual(self.reviewed()["use"]["observed"], "Borrowed | Owned")

    def test_review_survives_line_shift_and_diff_preserves_duplicate_rows(self):
        self.snapshot["warnings"] = [dict(site=self.site, kind="Double_Free", possible=False)] * 2
        before = dict(format=1, dataset="fixture", target="windows_amd64", include_tests=False,
                      review=self.reviewed(), warnings=copy.deepcopy(self.snapshot["warnings"]), allocations=[], resets=[])
        self.source.write_text("\nuse :: proc() {\nfree(p)\n}\n", encoding="utf-8")
        self.scope.update(first=2, last=4)
        self.site["line"] = 3
        after = dict(before, review=self.reviewed(), warnings=self.snapshot["warnings"])
        self.assertEqual(run.compare(before, after), [])
        diff = run.site_diff(before, after)["warnings"]
        self.assertEqual([row["count"] for row in diff["removed"]], [2])
        self.assertEqual([row["count"] for row in diff["added"]], [2])
        after["warnings"][0]["possible"] = True
        after["review"] = self.reviewed()
        self.assertEqual(len(run.compare(before, after)), 1)
        with self.assertRaisesRegex(ValueError, "different include_tests"):
            run.compare(before, dict(after, include_tests=True))


if __name__ == "__main__":
    unittest.main()
