"""Exercise the State benchmark's public options without using any project cache."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class StateBenchTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        tmp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(tmp.cleanup)
        cls.exe = Path(tmp.name) / ("state-bench.exe" if os.name == "nt" else "state-bench")
        subprocess.run(["odin", "build", "tools/state_bench", f"-out:{cls.exe}"],
                       cwd=ROOT, check=True)

    def bench(self, project, *args):
        return subprocess.check_output([self.exe, project, *args], cwd=ROOT, text=True)

    def test_fixture(self):
        project = "tests/fixtures/state_access"
        for target, total in (("linux_amd64", 44), ("windows_amd64", 43)):
            options = [f"-target:{target}", "-define:PICK_LEFT=true"]
            subprocess.run(["odin", "check", project, "-no-entry-point", *options],
                           cwd=ROOT, check=True)
            log = self.bench(project, "--coverage", *options)
            self.assertIn(f"selectors={total} resolved={total} unresolved=0 ", log)
            self.assertIn("gaps=0 ", log)
        self.assertNotIn("selectors=", self.bench(project))

    def test_grouped_results_and_timing(self):
        project = "tests/fixtures/state_query"
        for target in ("linux_amd64", "windows_amd64"):
            subprocess.run(["odin", "check", project, "-no-entry-point", f"-target:{target}"],
                           cwd=ROOT, check=True)
        log = self.bench(project, "state_query.State.mode")
        self.assertIn("All instances · writers=2 readers=2 occurrences=13", log)
        self.assertIn("state_query.edit  writes=3 reads=1", log)
        self.assertIn("s.mode += 1", log)
        self.assertIn("s^ = {} (whole-value replacement)", log)
        self.assertIn("local.mode = 2", log)
        self.assertIn("state_query.touch  writes=0 reads=0", log)
        self.assertIn("Global binding · writers=1", self.bench(project, "state_query.other"))
        self.assertIn("No direct writes found in this scope", self.bench(project, "state_query.Unused.never"))
        log = self.bench(project, "--queries")
        raw = dict(item.split("=") for item in log.splitlines()[0].split())
        grouped = dict(item.split("=") for item in log.splitlines()[1].split())
        self.assertEqual(grouped["grouped_hits"], raw["hits"])
        self.assertEqual(grouped["rejected"], "0")
        self.assertIn("large_p95_us", grouped)

    def test_missing_writes_with_successful_read_and_same_line_tuple(self):
        with tempfile.TemporaryDirectory() as tmp:
            # Intentionally incomplete editor input, separate from checked fixtures.
            Path(tmp, "main.odin").write_text("""package probe
Row :: struct { value: int }
change :: proc(r: ^Row, x: ^Missing, p: ^int) {
    x.value, r.value = r.value, 1
    x.value += 1
    p^ = 2
}
""", encoding="utf-8")
            log = self.bench(tmp, "--coverage")
            self.assertIn("selectors=3 resolved=1 unresolved=2 reads=1 ", log)
            self.assertIn("indirect_stores=1", log)
            self.assertIn("missed=2  probe.change  Unresolved or ambiguous field", log)
            self.assertIn("main.odin:4:7", log)
            result = self.bench(tmp, "probe.Row.value")
            self.assertIn("unresolved selector destinations=2 same spelling=2", result)
            self.assertEqual(result.count("Possible destination only"), 2)
            self.assertIn("probe.change  writes=1 reads=1", result)

    def test_collection_and_conditional_scope(self):
        with tempfile.TemporaryDirectory() as tmp:
            model = Path(tmp, "shared", "model")
            model.mkdir(parents=True)
            (model / "types.odin").write_text("package model\ncount: int\n", encoding="utf-8")
            Path(tmp, "main.odin").write_text("""package probe
import m "example:model"
set :: proc() {
    m.count = 1
    when #config(EXTRA, false) { m.count += 1 }
}
""", encoding="utf-8")
            log = self.bench(tmp, "-define:EXTRA=true", "--coverage")
            self.assertEqual(log.count("Missing collection example: 2 "), 1)
            self.assertIn("selectors=2 resolved=0 unresolved=2 ", log)
            log = self.bench(tmp, "--coverage", "-collection:example=shared")
            self.assertNotIn("Missing collection", log)
            self.assertIn("selectors=1 resolved=1 unresolved=0 ", log)
            self.assertFalse(Path(tmp, ".odviser").exists())


if __name__ == "__main__":
    unittest.main()
