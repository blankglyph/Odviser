import json
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest

from datasets import SHAPES, fingerprint, generate, snapshot
from monitor import measure, MIB
from report import group_samples, summary
from run import compare_cache, validate_inspection, validate_shape


class BenchTests(unittest.TestCase):
    def test_inspection_requires_map_coverage_and_real_selections(self):
        report = dict(outcomes=0, warnings=0, resets=0, counts=dict(map_outcomes=0),
                      calls=dict(map_build=1, first_lookup=1))
        self.assertTrue(validate_inspection(report))
        report.update(outcomes=2, warnings=1, resets=1)
        self.assertFalse(validate_inspection(report))
        report["calls"].update(first_outcome=1, repeat_outcome=1, first_warning=1,
                               first_reset=1, reset_dispatch=1)
        self.assertFalse(validate_inspection(report))
        report["counts"]["map_outcomes"] = 2
        self.assertTrue(validate_inspection(report))
        for name in report["calls"]:
            self.assertFalse(validate_inspection(dict(report, calls={**report["calls"], name: 0})))

    def test_recorded_samples(self):
        for name in ("self", "scaling", "graphs", "presentation"):
            log = Path(__file__).with_name("fixtures") / (name + ".jsonl")
            rows = list(map(json.loads, log.read_text().splitlines()))[1:]
            self.assertTrue(rows)
            for i, row in enumerate(rows):
                ds, engine = row["dataset"], row["engine"]
                with self.subTest(series=name, dataset=ds["name"], index=i):
                    self.assertEqual(row["status"], "ok")
                    self.assertGreater(row["peak_bytes"], 0)
                    self.assertGreater(engine["retained_rss_bytes"], 0)
                    self.assertGreater(engine["first_usable_ns"], 0)
                    self.assertLessEqual(engine["first_usable_ns"], engine["complete_ns"])
                    self.assertLessEqual(engine["complete_ns"], row["wall_ns"])
                    self.assertGreater(engine["calls"]["verification"], 0)
                    self.assertEqual(engine["calls"]["map_build"], int(row["mode"] == "desktop"))
                    if ds["name"] in ("scale", *SHAPES):
                        self.assertTrue(validate_shape(ds["name"], ds["lines"], engine))
                    self.assertEqual(engine["cache_hit"], row["cache"] == "warm")
                    if engine["cache_hit"]:
                        self.assertEqual(engine["calls"]["overview"], 0)
                        self.assertGreater(engine["counts"]["cached_files"], 0)
                        self.assertEqual(rows[i-1]["dataset"], ds)
                        self.assertEqual(rows[i-1]["cache"], "cold")
                        self.assertEqual(compare_cache(rows[i-1]["engine"], engine), [])
                    else:
                        self.assertEqual(engine["counts"]["memory_saves"], 1)
                        self.assertEqual(engine["calls"]["overview"], 1)

    def test_workload_and_cache_controls(self):
        counts = dict(allocations=27, releases=27, edges=81, fields=0)
        self.assertTrue(validate_shape("scale", 1000, counts))
        self.assertFalse(validate_shape("records", 1000, counts))
        self.assertFalse(validate_shape("aliases", 1000, counts))
        counts.update(files=1, declarations=27, values=274, outcomes=27, reads=0,
                      stores=0, resets=0, owners=0, groups=1, warnings=0, limits={})
        self.assertEqual(compare_cache(counts, dict(counts, cache_hit=True)), [])
        self.assertEqual(compare_cache(counts, dict(counts, warnings=1)), ["warnings"])

    def test_allocator_shape_needs_distinct_groups_and_results(self):
        counts = dict(groups=30, allocations=4, releases=2, outcomes=30)
        self.assertTrue(validate_shape("allocators", 2000, counts))
        for key in counts:
            self.assertFalse(validate_shape("allocators", 2000, dict(counts, **{key: counts[key]-1})))

    def test_receiver_shape_needs_object_flow_and_versions(self):
        counts = dict(allocations=166, releases=166, fields=332,
                      counts=dict(point_items=498, slots=166, field_summaries=166))
        self.assertTrue(validate_shape("receivers", 1000, counts))
        warm = dict(counts, cache_hit=True, counts=dict.fromkeys(counts["counts"], 0))
        self.assertTrue(validate_shape("receivers", 1000, warm))
        self.assertFalse(validate_shape("receivers", 1000, dict(warm, fields=0)))
        for key in counts["counts"]:
            empty = dict(counts["counts"], **{key: 0})
            self.assertFalse(validate_shape("receivers", 1000, dict(counts, counts=empty)))

    def test_caller_shape_needs_distinct_results(self):
        counts = dict(allocations=2, outcomes=332, releases=221)
        self.assertTrue(validate_shape("callers", 1000, counts))
        for key in counts:
            self.assertFalse(validate_shape("callers", 1000, dict(counts, **{key: counts[key] // 2})))

    def test_store_shape_needs_persistent_owners(self):
        counts = dict(stores=198, releases=99, owners=99, allocations=99)
        self.assertTrue(validate_shape("stores", 1000, counts))
        for key in counts:
            self.assertFalse(validate_shape("stores", 1000, dict(counts, **{key: 0})))

    def test_shapes(self):
        with TemporaryDirectory() as tmp:
            root = Path(tmp)
            seen = set()
            for shape in ("scale", *SHAPES):
                generate(root, shape, 6000)
                before = fingerprint(root)
                self.assertEqual(before["lines"], 6000)
                generate(root, shape, 6000)
                self.assertEqual(before, fingerprint(root))
                self.assertNotIn(before["sha256"], seen)
                seen.add(before["sha256"])
                subprocess.run(["odin", "check", root, "-no-entry-point"], check=True)

    def test_snapshot(self):
        with TemporaryDirectory() as tmp:
            src = Path(tmp)/"project"
            dest = Path(tmp)/"copy"
            (src/".odviser").mkdir(parents=True)
            (src/".odviser"/"hidden.odin").touch()
            (src/"settings.json").touch()
            (src/"x.odin").write_bytes(b"package x\n")
            snapshot(src, dest)
            self.assertEqual(list(dest.iterdir()), [dest/"x.odin"])
            self.assertEqual((dest/"x.odin").read_bytes(), b"package x\n")

    def test_guard(self):
        with TemporaryDirectory() as tmp:
            for cap, expected in [(1, "memory_guard"), (1024*MIB, "timeout")]:
                row = measure([sys.executable, "-c", "import time;time.sleep(10)"],
                              Path(tmp), .25, cap, 1)
                self.assertEqual(row["status"], expected)
                self.assertNotEqual(row["exit_code"], 0)

    def test_reporting(self):
        with TemporaryDirectory() as tmp:
            path = Path(tmp)/"log"
            with path.open("w") as f:
                print(json.dumps(dict(hardware={}, binaries={"engine":"test"})), file=f)
                for n in [3, 5, 900]:
                    row = dict(dataset=dict(name="x", lines=1, sha256="sha"), mode="engine",
                               cache="cold", status="ok" if n != 900 else "timeout",
                               engine=dict(first_usable_ns=1, complete_ns=n, retained_rss_bytes=5,
                                           times_ns={}, counts={}, calls={}, warnings=n))
                    print(json.dumps(row), file=f)
            groups = group_samples([path])
            result = summary(*next(iter(groups.items())))
            self.assertEqual(result["complete_ns"], dict(median=4, low=3, high=5))
            self.assertEqual(result["excluded"], ["timeout"])
            self.assertEqual(result["drift"], ["warnings"])


if __name__ == "__main__":
    unittest.main()
