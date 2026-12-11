"""Adversarial checks of the gate, independent of the current analyzer."""
from copy import deepcopy
import json
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

from compare import anchors, coverage, differences, digest, encode, parse, resolve, SITES
from run_suite import compare_run, versions


def snapshot():
    report = dict(limits={k:0 for k in (
        "overview","conditions","points","reset_discovery","ordered_allocations","ownership_observations",
        "async_handoffs","borrow_queries","summarized_loops","summarized_containers")},paths=[])
    return dict(views=[dict(view=[dict(incomplete=False)], report=[report])],
                proofs=[dict(query={"kind":"Outcome","index":1}, stop="Complete", site="x.odin:2",
                             steps=[{"site":"A"},{"site":"B"},{"site":"A"}])])


class EquivalenceTests(unittest.TestCase):
    def test_paths_order_multiplicity_types(self):
        original = snapshot()
        for steps in [["A","B"], ["B","A","A"], ["A","B","A","A"], ["A","C","A"]]:
            changed = deepcopy(original)
            changed["proofs"][0]["steps"] = [dict(site=s) for s in steps]
            diff = list(differences(original, changed))
            self.assertTrue(diff)
            self.assertTrue(diff[0]["path"].startswith("/proofs/0/steps/"))
        self.assertTrue(list(differences({"x":1},{"x":True})))
        self.assertTrue(list(differences({"x":None},{})))
        self.assertTrue(list(differences([],None)))
        self.assertFalse(list(differences(dict(a=1,b=2),dict(b=2,a=1))))

    def test_site_pool_permutation_and_anchors(self):
        a = dict(file="x.odin",procedure="pkg.f",line=2,column=4,iteration="1")
        b = dict(a,iteration="2")
        symbols = {}
        x = anchors([a,b],symbols)
        y = anchors([b,a],symbols)
        self.assertEqual(resolve({"caller":1},x,SITES),resolve({"caller":2},y,SITES))
        self.assertNotEqual(resolve({"caller":1},x,SITES),resolve({"caller":1},y,SITES))
        self.assertNotEqual(anchors([dict(a,column=5)],symbols)[1],x[1])
        with self.assertRaises(ValueError):
            resolve({"caller":-1},x,SITES)

    def test_matched_limits_are_not_passes(self):
        with TemporaryDirectory() as tmp:
            for mutate in (
                lambda s:s["proofs"][0].update(stop="Search_Limit"),
                lambda s:s["views"][0]["view"][0].update(incomplete=True),
                lambda s:s["views"][0]["report"][0]["limits"].update(points=True),
                lambda s:s.update(reset_queries=[dict(result=dict(limited=True))]),
                lambda s:s.update(outcomes=[dict(lifetime=dict(state="Incomplete"))]),
            ):
                s=snapshot()
                mutate(s)
                self.assertEqual(compare_run(Path(tmp),"test",s,s,{})["status"],"MATCH_LIMITED")
            s=snapshot()
            s["proofs"][0]["stop"]="Opaque_Call"
            self.assertEqual(compare_run(Path(tmp),"test",s,s,{})["status"],"MATCH_UNCERTAIN")

    def test_diffs_preserve_source_context_and_both_values(self):
        ref=snapshot()
        after=deepcopy(ref)
        after["proofs"][0]["stop"]="Unknown_Origin"
        with TemporaryDirectory() as tmp:
            row=compare_run(Path(tmp),"fault",ref,after,{})
            self.assertEqual(row["status"],"DIFFERENT")
            d=json.loads((Path(tmp)/row["diff"]).read_text())
            self.assertEqual((d["path"],d["before"],d["after"]),("/proofs/0/stop","Complete","Unknown_Origin"))
            self.assertEqual(d["context"]["site"],"x.odin:2")

    def test_missing_sections_and_truncation(self):
        for text in ("","execution {}\n","execution {}\ndictionary {}\nfinished {\"ok\":true}\n",
                     'execution {"workers":1,"workers":3}\n'):
            with self.assertRaises((KeyError,ValueError)):
                parse(text.encode(),[])

    def test_edit_preserves_size_and_timestamp(self):
        with TemporaryDirectory() as tmp:
            root=Path(tmp)
            entry=root/"entry.odin"
            entry.write_bytes(b"free(p)")
            old=entry.stat()
            sequence=versions(root,"edit_sequence")
            self.assertEqual(next(sequence),"base")
            self.assertEqual(next(sequence),"same_size_edit")
            self.assertNotEqual(entry.read_bytes(),b"free(p)")
            self.assertEqual(entry.stat().st_mtime_ns,old.st_mtime_ns)
            self.assertEqual(entry.stat().st_size,old.st_size)
            self.assertEqual(list(sequence),["added_caller","renamed","reverted"])
            self.assertEqual(entry.read_bytes(),b"free(p)")

    def test_incomplete_negative_control(self):
        s=snapshot()
        s["proofs"].append(dict(budget_probe=True,stop="Search_Limit"))
        self.assertEqual(coverage(s)["probes"],{"Search_Limit":1})
        self.assertFalse(coverage(s)["limits"])
        s["proofs"][0]["stop"]="Search_Limit"
        self.assertTrue(coverage(s)["limits"])


    def test_independent_coverage_flags(self):
        for flag in ("allocator","scope","interrupted","returned_values","handoffs","type_resolution"):
            s=snapshot()
            s["views"][0]["report"][0]["limits"][flag]=True
            self.assertTrue(coverage(s)["limits"],flag)
        s=snapshot()
        s["views"][0]["view"][0]["uncertain"]=[7]
        self.assertTrue(coverage(s)["uncertainty"])


if __name__ == "__main__":
    unittest.main()

