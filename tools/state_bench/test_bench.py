"""Exercise the State benchmark's public options without using any project cache."""
import argparse
import contextlib
import io
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import unittest
from unittest import mock

import aliases
import calls
import desktop
import effects
import expectations
import pairs
import run
import unknowns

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

    def test_saved_expectation_workload(self):
        with tempfile.TemporaryDirectory() as tmp:
            project = Path(tmp)
            data = expectations.generate(project, 8)
            self.assertIn("contracts=0", self.bench(project, "--check-readonly"))
            metadata = project / ".odviser" / "readonly.json"
            metadata.parent.mkdir()
            metadata.write_bytes(data)
            result = subprocess.run([self.exe, tmp, "--check-readonly"], cwd=ROOT,
                                    text=True, capture_output=True)
            self.assertEqual(result.returncode, 1)
            self.assertIn("contracts=8 verified=2 violated=4 unverified=2 invalid=0", result.stdout)
            self.assertEqual(metadata.read_bytes(), data)

    def test_saved_expectations(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            path = root / ".odviser" / "readonly.json"
            path.parent.mkdir()
            source = root / "main.odin"
            item = dict(file="main.odin", package_name="demo", procedure="inspect", parameter="p", input=1)
            path.write_text(json.dumps([item]))
            for body, code, label in (("_=p^", 0, "Verified"), ("p^=2", 1, "Violated"),
                                      ("f(p)", 1, "Unverified")):
                source.write_text("package demo\ninspect :: proc(p:^int,f:proc(^int)) { " + body + " }\n")
                result = subprocess.run([self.exe, tmp, "--check-readonly"], cwd=ROOT,
                                        text=True, capture_output=True)
                self.assertEqual(result.returncode, code, result.stderr)
                self.assertIn(f"{label} demo.inspect(p)  saved", result.stdout)
                trace = self.bench(tmp, "--parameter-trace:demo.inspect[0]")
                self.assertIn(f"Read-only contract {label}", trace)
                self.assertIn(".odviser/readonly.json", trace)
            self.assertEqual(path.read_text(), json.dumps([item]))
            self.assertEqual(list(path.parent.iterdir()), [path])
            source.write_text("package demo\ninspect :: proc(q:^int) { _=q^ }\n")
            for data, msg in (([item], "Invalid demo.inspect(p)"), ([item, item], "duplicate"),
                              (dict(), "Invalid or unsupported"), ([dict(item, file="../x.odin")], "Invalid")):
                path.write_text(json.dumps(data))
                result = subprocess.run([self.exe, tmp, "--check-readonly"], cwd=ROOT,
                                        text=True, capture_output=True)
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertIn(msg, result.stdout)
                self.assertEqual(path.read_text(), json.dumps(data))

    def test_contract_evidence_and_target(self):
        project = "tests/fixtures/state_contracts"
        for target, verified, violated in (("linux_amd64", 4, 5), ("windows_amd64", 3, 6)):
            result = subprocess.run([self.exe, project, "--check-readonly", f"-target:{target}"],
                                    cwd=ROOT, text=True, capture_output=True)
            self.assertEqual(result.returncode, 1, result.stderr)
            self.assertIn(f"contracts=10 verified={verified} violated={violated} unverified=1 invalid=0",
                          result.stdout)
            self.assertIn("main.odin:12:1 Violated state_contracts.indirect(r)", result.stdout)
            self.assertIn("state_contracts.relay Call via alias", result.stdout)
            self.assertIn("state_contracts.unknown Unknown (Call)", result.stdout)
        trace = self.bench(project, "--parameter-trace:state_contracts.indirect[0]")
        self.assertIn("Read-only contract Violated at main.odin:12", trace)
        self.assertNotIn("Read-only contract", self.bench(project, "--parameter-trace:state_contracts.read[0]"))

    def test_local_when_constants_in_comments_and_saved_expectations(self):
        package = "state_when_scope"
        fixture = ROOT / "tests/fixtures" / package
        source = (fixture / "main.odin").read_text()
        marker = "// odviser:readonly p\n"
        with tempfile.TemporaryDirectory() as tmp:
            saved = Path(tmp)
            (saved / "main.odin").write_text(source.replace(marker, ""))
            items = [dict(file="main.odin", package_name=package, procedure=name, parameter="p", input=1)
                     for name in re.findall(marker + r"(\w+) :: proc", source)]
            (saved / ".odviser").mkdir()
            (saved / ".odviser/readonly.json").write_text(json.dumps(items))
            for target, verified in (("linux_amd64", 2), ("windows_amd64", 1)):
                flag = f"-target:{target}"
                self.assertIn("selectors=1 resolved=1 unresolved=0", self.bench(fixture, "--coverage", flag))
                for project in (fixture, saved):
                    with self.subTest(target=target, saved=project == saved):
                        result = subprocess.run([self.exe, project, "--check-readonly", flag],
                                                cwd=ROOT, text=True, capture_output=True)
                        self.assertEqual(result.returncode, 1, result.stderr)
                        self.assertIn(f"contracts=8 verified={verified} violated={8-verified} unverified=0 invalid=0",
                                      result.stdout)
                        for writer in ("local_setting", "conditional_value", "local_callback"):
                            self.assertIn(f"Violated {package}.{writer}(p)", result.stdout)
                        self.assertIn(f"Verified {package}.read_only(p)", result.stdout)

    def test_when_coverage_respects_generic_and_boolean_bindings(self):
        fixture = ROOT / "tests/fixtures/state_when_names"
        for target in ("linux_amd64", "windows_amd64"):
            with self.subTest(target=target):
                report = self.bench(fixture, "--coverage", f"-target:{target}")
                self.assertIn("selectors=3 resolved=3 unresolved=0", report)

    def test_writes_after_branches_defers_and_local_calls(self):
        for package, writes, reader in (
                ("state_alias_control_flow", ("target_alias", "deferred_assignment"), "before_exit"),
                ("state_implicit_calls", ("implicit_cleanup", "local_shadow"), "pure_cleanup")):
            for target in ("linux_amd64", "windows_amd64"):
                with self.subTest(package=package, target=target):
                    result = subprocess.run([self.exe, ROOT / "tests/fixtures" / package,
                                             "--check-readonly", f"-target:{target}"],
                                            cwd=ROOT, text=True, capture_output=True)
                    self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
                    for name in writes:
                        self.assertIn(f"Violated {package}.{name}(p)", result.stdout)
                    self.assertIn(f"Verified {package}.{reader}(p)", result.stdout)

    def test_target_never_falls_back_to_the_host(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "control.odin").write_text("package probe\n")
            (root / "mut_windows.odin").write_text(
                "package probe\n// odviser:readonly p\nchange :: proc(p:^int){ p^ = 1 }\n")
            for target in ("no_such_target", "windows-amd64", "windows", "linux_missing",
                           "windows_wasm32", "linux_amd64_typo", "freestanding_amd64_invalid"):
                result = subprocess.run([self.exe, tmp, "--check-readonly", "-target:" + target],
                                        cwd=ROOT, text=True, capture_output=True)
                self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
                self.assertIn("Unsupported Odin target", result.stderr)
                self.assertNotIn("contracts=", result.stdout)
            self.assertIn("contracts=0", self.bench(tmp, "--check-readonly", "-target:freestanding_amd64_sysv"))
            result = subprocess.run([self.exe, tmp, "--check-readonly", "-target:windows_amd64"],
                                    cwd=ROOT, text=True, capture_output=True)
            self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
            self.assertIn("Violated probe.change(p)", result.stdout)

    def test_contracts_around_attributes(self):
        with tempfile.TemporaryDirectory() as tmp:
            source = Path(tmp) / "main.odin"
            for comment, count in (("// odviser:readonly b", 2), ("// Other documentation", 1)):
                source.write_text("package probe\n// odviser:readonly a\n@(private)\n" + comment +
                                  "\nboth :: proc(a,b:^int) { a^ = b^ }\n")
                result = subprocess.run([self.exe, tmp, "--check-readonly"], cwd=ROOT,
                                        text=True, capture_output=True)
                self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
                self.assertIn("main.odin:2:1 Violated probe.both(a)", result.stdout)
                self.assertIn(f"contracts={count} verified={count - 1} violated=1", result.stdout)

    def test_contract_exit_codes(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "main.odin"
            for directive, body, code, expected in (
                    ("// odviser:readonly p", "_ = p^", 0, "verified=1"),
                    ("// odviser:readonly p\n", "p^ = 1", 0, "contracts=0"),
                    ("// odviser:readonly p", "p^ = 1", 1, "violated=1"),
                    ("// odviser:readonly p", "f(p)", 1, "unverified=1"),
                    ("// odviser:readonly q", "_ = p^", 1, "invalid=1"),
                    ("// odviser:readonly p", "p^ =", 1, "verified=0")):
                source = f"package probe\n{directive}\nprobe :: proc(p:^int, f:proc(^int)) {{ {body} }}\n"
                path.write_text(source)
                result = subprocess.run([self.exe, tmp, "--check-readonly"], cwd=ROOT,
                                        text=True, capture_output=True)
                self.assertEqual(result.returncode, code, result.stdout + result.stderr)
                self.assertIn(expected, result.stdout.splitlines()[-1].split())
                self.assertEqual(path.read_text(), source)
                self.assertEqual(list(Path(tmp).iterdir()), [path])

    def test_contract_hidden_by_parser_recovery(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "main.odin"
            path.write_text("package probe\nMissing_Brace :: struct {\n"
                            "// odviser:readonly p\nset :: proc(p:^int) { p^=1 }\n")
            result = subprocess.run([self.exe, tmp, "--check-readonly"], cwd=ROOT,
                                    text=True, capture_output=True)
            self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
            self.assertIn("main.odin Tooling parser errors", result.stdout)

    def test_desktop_inputs(self):
        log = io.StringIO()

        def measure(exe, project, mode, inputs):
            i = mocked.call_count
            return dict(mode=mode, builds=1, queries=2, badge_queries=2, syntax_pending=mode == "cached",
                        hops=32 if inputs == "deep" else 2, first_label_ms=i, second_input_ms=2, explanation_ms=1)

        with tempfile.TemporaryDirectory() as tmp, mock.patch.object(
                desktop, "measure_desktop", side_effect=measure) as mocked, mock.patch.object(
                desktop.effects, "generate_effects") as generate, mock.patch.object(
                desktop, "fingerprint", return_value={"files": 1}):
            desktop.measure_inputs(log, self.exe, Path(tmp) / "source", {"files": 2}, 3)
            generate.assert_called_once_with(Path(tmp) / "chain", "chain", 10000, seed=42)
        rows = [json.loads(line) for line in log.getvalue().splitlines()]
        self.assertEqual(len(rows), 24)
        self.assertEqual([row["warmup"] for row in rows[:5]], [True, True, False, False, False])
        self.assertEqual(rows[5]["input_summary"]["first_label_ms"], dict(median=4, q1=3.5, q3=4.5))
        self.assertEqual(rows[-1]["workload"], "inputs-deep")
        self.assertEqual(rows[-1]["dataset"]["files"], 1)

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

    def test_field_examples_and_timing(self):
        project = "tests/fixtures/state_witnesses"
        report = self.bench(project, "--field-examples:state_witnesses.Row.value")
        self.assertIn("examples=16 inputs=7 limited=false", report)
        self.assertEqual(report.count("state_witnesses.root[0] Call"), 4)
        self.assertNotIn("state_witnesses.other", report)
        self.assertIn("state_witnesses.slot[0] Return result=0", report)
        stats = dict(item.split("=") for item in self.bench(project, "--field-timing").splitlines()[-1].split())
        self.assertEqual(stats["field_samples"], "200")
        self.assertEqual(stats["limited"], "0")
        self.assertGreater(int(stats["examples"]), int(stats["inputs"]))
        self.assertGreaterEqual(float(stats["field_p95_us"]), float(stats["field_p50_us"]))

    def test_field_routes_and_limits(self):
        def routes(shape, size, seed, limited=False):
            with tempfile.TemporaryDirectory() as tmp:
                effects.generate_effects(Path(tmp), shape, size, seed=seed)
                report = self.bench(tmp, "--field-examples:state_graph.Player.health")
            self.assertIn("limited=" + str(limited).lower(), report)
            paths = [tuple(re.findall(r"state_graph\.(\w+)\[0\]", part))
                     for part in report.split("Indirect hops=")[1:]]
            self.assertEqual(len(paths), len(set(paths)))
            return set(paths)

        # Exhaust every route through three diamonds, including alternatives
        # below a shared first edge. Reorder declarations independently.
        graph = effects.graph("diamond", 3)

        def walk(node):
            if not graph[node]:
                yield (node,)
            for child in graph[node]:
                for suffix in walk(child):
                    yield (node,) + suffix

        expected = {path for node in graph if graph[node] for path in walk(node)}
        for seed in (5, 17):
            self.assertEqual(routes("diamond", 3, seed), expected)
        self.assertEqual(len(routes("chain", 31, 4)), 31)
        self.assertEqual(len(routes("chain", 32, 4, limited=True)), 31)
        self.assertEqual(len(routes("cycle", 4, 4)), 5)
        sample = routes("fanout", 20, 9, limited=True)
        self.assertEqual(len(sample), 20 + 8)
        self.assertEqual(sample, routes("fanout", 20, 8, limited=True))
        self.assertEqual(len(routes("fanout", 2050, 2, limited=True)), 2048)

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

    def test_snapshot_identity_and_real_cache_hit(self):
        for project in ("state_access", "state_query", "state_effects", "state_calls", "state_ranges", "state_mutators", "state_models"):
            root = ROOT / "tests/fixtures" / project
            for target in ("linux_amd64", "windows_amd64"):
                option = f"-target:{target}"
                subprocess.run(["odin", "check", root, "-no-entry-point", option], cwd=ROOT, check=True)
                cold = self.bench(root, "--snapshot", option)
                self.assertEqual(cold, self.bench(root, "--snapshot-cached", option))
                self.assertNotIn(str(root), cold)
                self.assertNotIn("%!", cold)
            if project == "state_query":
                self.assertRegex(cold, r'query "model/model.odin:\d+:model.Task" "state" Ready 3 1')
                self.assertRegex(cold, r'group "calls.odin:\d+:state_query.wake_sleepers" 1 0 \[2\]')
                self.assertIn('Whole_Value Resolved "=" "{}"', cold)
                self.assertIn('"never" Ready 0 0', cold)
            if project == "state_effects":
                self.assertIn('"health" Ready 8 4', cold)
                self.assertIn('"p.health" "" true true "=" "1"', cold)

    def test_frozen_direct_results(self):
        source = ROOT / "tests/fixtures/state_effects/main.odin"
        golden = Path(__file__).with_name("fixtures") / "state_effects.txt"
        # Compare independently of checkout path and Git's newline settings.
        with tempfile.TemporaryDirectory() as tmp:
            Path(tmp, source.name).write_bytes(source.read_text(encoding="utf-8").encode())
            expected = golden.read_text(encoding="utf-8")
            for mode in ("--snapshot", "--snapshot-cached"):
                self.assertEqual(self.bench(tmp, mode), expected)

    def test_snapshot_distinguishes_equal_counts_and_diagnostics(self):
        with tempfile.TemporaryDirectory() as tmp:
            captures = []
            for name in ("a", "b"):
                source = Path(tmp, name)
                source.mkdir()
                (source / "testcase.odin").write_text(
                    "package probe\nT :: struct { x: int }\n"
                    "set :: proc(a, b: ^T, u: ^Missing) { "+name+".x = 1; u.x = 2 }\n",
                    encoding="utf-8")
                captures.append(self.bench(source, "--snapshot"))
                self.assertIn("possible 0 Possible", captures[-1])
                self.assertIn("Unresolved or ambiguous field", captures[-1])
                self.assertNotIn("%!", captures[-1])
                self.assertEqual(captures[-1], self.bench(source, "--snapshot-cached"))
                self.assertFalse((source / ".odviser").exists())
            self.assertNotEqual(*captures)
            self.assertEqual(captures[0].count("\nsite "), captures[1].count("\nsite "))
            paths = [Path(tmp, name+".txt") for name in ("base", "other")]
            for path, text in zip(paths, captures):
                path.write_text(text, encoding="utf-8")
            with mock.patch.object(run, "invoke_file", side_effect=[({}, paths[i]) for i in (0, 0, 1)]):
                with self.assertRaisesRegex(ValueError, "candidate --snapshot differs at line"):
                    run.check_snapshots(["a", "b"], None, None, [], Path(tmp, "baseline.txt.gz"))

    def test_paired_deltas_keep_order_and_exclude_warmups(self):
        sequence = []
        def measure(side):
            sequence.append(side)
            return {"ms": 5000 if len(sequence) <= 4 else 10 + side*2}
        out = io.StringIO()
        with contextlib.redirect_stdout(io.StringIO()):
            pairs.measure_pairs(out, [0, 1], "tiny", {}, 3, measure, ("ms",))
        self.assertEqual(sequence, [0, 1, 1, 0, 0, 1, 1, 0, 0, 1])
        rows = [json.loads(line) for line in out.getvalue().splitlines()]
        self.assertEqual([row["warmup"] for row in rows[:-1]], [True, True, False, False, False])
        self.assertEqual(rows[-1]["summary"]["ms"],
                         dict(baseline=10, candidate=12, delta=2, q1=2, q3=2))

    def test_compare_fixture_end_to_end(self):
        args = argparse.Namespace(project=ROOT / "tests/fixtures/state_effects",
                                  repeat=1, queries=True, coverage=True, parameters=True)
        with tempfile.TemporaryDirectory() as tmp:
            log = Path(tmp, "pairs.jsonl")
            with log.open("w", encoding="utf-8") as out, contextlib.redirect_stdout(io.StringIO()):
                run.compare([self.exe, self.exe], args, [], out)
            rows = [json.loads(line) for line in log.read_text().splitlines()]
            self.assertEqual(rows[0]["equivalence"]["sites"], 22)
            self.assertTrue((log.parent / rows[0]["equivalence"]["snapshot"]).is_file())
            self.assertEqual([r["workload"] for r in rows if "summary" in r], ["project", "project-queries"])
            coverage = [r["coverage"] for r in rows if "coverage" in r]
            self.assertEqual(coverage[0], coverage[1])
            self.assertEqual(rows[-1]["formals"], 22)
            self.assertEqual(rows[-1]["lookups"], 200)
            self.assertGreater(rows[-1]["bytes_per_formal"], 0)
            self.assertIn("parameter_p95_us", rows[-1]["parameter_medians"])

    def test_parameter_summary_and_reference_uses(self):
        root = ROOT / "tests/fixtures/state_parameters"
        for target, left in (("linux_amd64", False), ("windows_amd64", True)):
            flags = [f"-target:{target}", f"-define:LEFT={str(left).lower()}"]
            subprocess.run(["odin", "check", root, "-no-entry-point", *flags], cwd=ROOT, check=True)
            log = self.bench(root, "--parameters", *flags)
            self.assertIn("formals=29 uses=33 stores=13 addresses=3 unresolved=1", log)
            self.assertIn("direct=13 read_only=14 unknown=1 indirect=1", log)
            self.assertIn("Write.items[].value deferred", log)
            self.assertIn("Read_Write.link^.value", log)
            self.assertIn("Address.value call=state_parameters.store[0]", log)
            self.assertIn("select_target[0] a "+("Direct" if left else "Read_Only"), log)
            self.assertNotIn("scalar[0]", log)
        log = self.bench(root, "--parameter-timing")
        self.assertEqual(len(log.splitlines()), 1)
        self.assertIn("lookups=200", log)
        with tempfile.TemporaryDirectory() as tmp:
            Path(tmp, "main.odin").write_text("package probe\nf :: proc(x:int) { _ = x }\n")
            log = self.bench(tmp, "--parameter-timing")
            self.assertIn("formals=0", log)
            self.assertIn("lookups=0", log)

    def test_rank_unknown_inputs(self):
        report = self.bench("tests/fixtures/state_ranges", "--parameters")
        entries = unknowns.parse(report)
        affected, sole, propagated = unknowns.rank(entries)
        # mixed has a Call gap but a known write wins.
        self.assertEqual(affected, {"Range": 3, "Call": 1, "Store": 3})
        self.assertEqual(sole, affected)
        self.assertEqual(propagated, 0)
        calls = unknowns.parse(self.bench("tests/fixtures/state_calls", "--parameters"))
        self.assertEqual(unknowns.rank(calls)[2], 2)
        with self.assertRaisesRegex(ValueError, "Incomplete"):
            unknowns.parse(report.splitlines()[0])
        with self.assertRaisesRegex(ValueError, "identities"):
            unknowns.changes(calls, entries)

    def test_unknown_transitions(self):
        report = """formals=2 unknown=2 direct=0 indirect=0 read_only=0
a file:1:6 pkg.f[0] p Unknown
  2:1 Read unknown=Range
  3:1 Read unknown=Range
  4:1 Read unknown=Call
a file:1:9 pkg.f[1] q Unknown
  unknown_hops=1
"""
        before = unknowns.parse(report)
        self.assertEqual(unknowns.rank(before), ({"Range": 1, "Call": 1}, {}, 1))
        after = unknowns.parse("""formals=2 unknown=1 direct=0 indirect=0 read_only=1
a file:1:9 pkg.f[1] q Unknown
  unknown_hops=1
a file:1:6 pkg.f[0] p Read_Only
""")
        self.assertEqual(unknowns.changes(before, after), [("a file:1:6 pkg.f[0] p", "Unknown", "Read_Only")])

    def test_profile_and_read_only_audit(self):
        root = ROOT / "tests/fixtures/state_calls"
        profile = dict(field.split("=") for field in self.bench(root, "--profile").split())
        self.assertEqual(set(profile), {"state_ms", "prepare_ms", "scan_ms", "sort_ms",
                                        "direct_ms", "publish_ms", "propagate_ms"})
        self.assertTrue(all(float(value) >= 0 for value in profile.values()))
        for fixture in ("state_aliases", "state_calls", "state_parameters", "state_ranges", "state_mutators", "state_models"):
            source = ROOT / "tests/fixtures" / fixture
            audit = dict(field.split("=") for field in self.bench(source, "--audit-read-only").split())
            report = dict(field.split("=") for field in self.bench(source, "--parameter-timing").split())
            self.assertEqual(audit["read_only"], report["read_only"])
            self.assertGreater(int(audit["read_only"]), 0)
            self.assertEqual(audit["contradictions"], "0")
            if fixture == "state_calls":
                self.assertGreater(int(audit["calls"]), 0)
                self.assertGreater(int(audit["local_copies"]), 0)

    def test_library_models_and_evidence(self):
        root = ROOT / "tests/fixtures/state_models"
        for target in ("linux_amd64", "windows_amd64"):
            option = f"-target:{target}"
            report = self.bench(root, "--parameters", option)
            self.assertIn("direct=22 read_only=13 unknown=9 indirect=2", report)
            self.assertIn("model_reads=11 model_writes=25", report)
            self.assertIn("Read[] model=builtin.copy", report)
            self.assertIn("Read_Write.data[] via_alias deferred model=core:slice.swap", report)
            self.assertIn("Read^ model=core:sync.atomic_load", report)
            trace = self.bench(root, "--parameter-trace:state_models.forward[0]", option)
            self.assertIn("Indirect hops=1 path=.data[]", trace)
            self.assertIn("state_models.transfer[0] Write model=builtin.copy", trace)
            trace = self.bench(root, "--parameter-trace:state_models.returned[0]", option)
            self.assertIn("state_models.view[0] Return result=0", trace)
            self.assertIn("Read_Write via_alias model=core:slice.reverse", trace)

    def test_operation_models_on_both_targets(self):
        # One compiler-checked caller per operation. Keep expected operand
        # directions independent of the analyzer's table and its counters.
        source = ['package models', 'import "core:slice"', 'import "core:bytes"',
                  'import "core:sync"', 'import "core:mem"']
        expected = {}
        read, write, update = "Read", "Write", "Read_Write"

        def group(package, names, params, args, *kinds):
            for operation in names.split():
                proc = f"check_{package}_{operation}"
                callee = operation if package == "builtin" else f"{package}.{operation}"
                model = f"builtin.{operation}" if package == "builtin" else f"core:{callee}"
                discard = ""
                if kinds[0] == read and package in ("mem", "slice"):
                    discard = "_,_=" if operation.startswith("linear_search") else "_="
                source.append(f"{proc} :: proc({params}) {{ {discard}{callee}({args}) }}")
                for pos, kind in enumerate(kinds):
                    expected[f"models.{proc}[{pos}]"] = (kind, model)

        group("builtin", "append append_elem append_elems ordered_remove unordered_remove",
              "a:^[dynamic]int", "a,1", update)
        group("builtin", "reserve non_zero_reserve resize non_zero_resize", "a:^[dynamic]int", "a,1", update)
        group("builtin", "clear", "a:^[dynamic]int", "a", update)
        group("builtin", "append_elem_string append_string", "a:^[dynamic]u8", 'a,"abc"', update)
        group("builtin", "remove_range", "a:^[dynamic]int", "a,0,1", update)
        group("builtin", "copy copy_slice", "a,b:[]int", "a,b", write, read)
        group("builtin", "copy_from_string", "a:[]u8,s:string", "a,s", write)
        group("builtin", "copy_from_string16", "a:[]u16,s:string16", "a,s", write)
        group("slice", "sort reverse", "a:[]int", "a", update)
        group("slice", "swap", "a:[]int", "a,0,1", update)
        group("slice", "rotate_left rotate_right", "a:[]int", "a,1", update)
        group("slice", "swap_between swap_with_slice", "a,b:[]int", "a,b", update, update)
        group("slice", "fill", "a:[]int", "a,1", write)
        group("slice", "zero", "a:[]int", "a", write)
        group("slice", "equal simple_equal prefix_length suffix_length", "a,b:[]int", "a,b", read, read)
        group("slice", "contains count linear_search linear_search_reverse", "a:[]int", "a,1", read)
        group("slice", "is_sorted clone clone_to_dynamic", "a:[]int", "a", read)
        group("bytes", "compare contains equal equal_fold has_prefix has_suffix index last_index count",
              "a,b:[]byte", "a,b", read, read)
        group("bytes", "index_byte last_index_byte", "a:[]byte", "a,1", read)
        group("bytes", "rune_count clone", "a:[]byte", "a", read)
        group("mem", "compare", "a,b:[]byte", "a,b", read, read)
        group("sync", "mutex_lock mutex_unlock mutex_try_lock", "a:^sync.Mutex", "a", update)
        group("sync", "atomic_load", "a:^int", "a", read)
        group("sync", "atomic_load_explicit", "a:^int", "a,.Seq_Cst", read)
        group("sync", "atomic_store", "a:^int", "a,1", write)
        group("sync", "atomic_store_explicit", "a:^int", "a,1,.Seq_Cst", write)
        group("sync", "atomic_add atomic_sub", "a:^int", "a,1", update)
        group("sync", "atomic_add_explicit atomic_sub_explicit", "a:^int", "a,1,.Seq_Cst", update)

        with tempfile.TemporaryDirectory() as tmp:
            Path(tmp, "main.odin").write_text("\n".join(source) + "\n")
            for target in ("linux_amd64", "windows_amd64"):
                option = f"-target:{target}"
                subprocess.run(["odin", "check", tmp, "-no-entry-point", option], cwd=ROOT, check=True)
                report = self.bench(tmp, "--parameters", option)
                seen = set()
                for line in report.splitlines()[1:]:
                    if not line.startswith("  "):
                        _, name, _, effect = line.split()
                        kind, model = expected[name]
                        self.assertEqual(effect, "Read_Only" if kind == read else "Direct", line)
                    elif " model=" in line:
                        # Dynamic array operations can supply both header and backing uses.
                        actual = line.split()[1].rstrip("^[]")
                        self.assertEqual((actual, line.split(" model=")[1]), (kind, model), name)
                        seen.add(name)
                self.assertEqual(seen, set(expected))

    def test_models_require_resolved_identity(self):
        # A project package named slice can provide the exact same signatures.
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            package = root / "slice"
            package.mkdir()
            (package / "user.odin").write_text("""package slice
reverse :: proc(array:[]int) {}
equal :: proc(a,b:[]int) -> bool { a[0]=b[0]; return true }
""")
            (root / "main.odin").write_text("""package probe
import "slice"
copy :: proc(dst,src:[]int) { src[0]=dst[0] }
custom :: proc(a,b:[]int) { slice.reverse(a); _=slice.equal(b,a); copy(a,b) }
""")
            subprocess.run(["odin", "check", root, "-no-entry-point"], cwd=ROOT, check=True)
            report = self.bench(root, "--parameters")
            self.assertIn("probe.custom[0] a Read_Only", report)
            self.assertIn("probe.custom[1] b Indirect", report)
            self.assertIn("model_reads=0 model_writes=0", report)

    def test_returned_aliases_and_evidence(self):
        root = ROOT / "tests/fixtures/state_returns"
        for target in ("linux_amd64", "windows_amd64"):
            option = f"-target:{target}"
            subprocess.run(["odin", "check", root, "-no-entry-point", option], cwd=ROOT, check=True)
            report = self.bench(root, "--parameters", option)
            self.assertIn("direct=19 read_only=26 unknown=9 indirect=2", report)
            self.assertIn("Read via_alias result=1 from=state_returns.split[1]", report)
            self.assertIn("Write.value via_alias from=state_returns.swap[0]", report)
            self.assertIn("unknown=Limit", report)
            self.assertIn("read_only=26", self.bench(root, "--audit-read-only", option))
            self.assertEqual(self.bench(root, "--snapshot", option), self.bench(root, "--snapshot-cached", option))
        trace = self.bench(root, "--parameter-trace:state_returns.pass[0]")
        self.assertIn("Indirect hops=1 path=.link.value", trace)
        self.assertIn("state_returns.field[0] Return result=0", trace)
        self.assertIn("state_returns.set[0] Write", trace)
        trace = self.bench(root, "--parameter-trace:state_returns.first[1]")
        self.assertIn("state_returns.swap[1] Return result=0", trace)

    def test_mixed_return_slots(self):
        with tempfile.TemporaryDirectory() as tmp:
            Path(tmp, "main.odin").write_text("""package probe
N :: struct { v:int, p:^N }
parts :: proc(p:^N) -> (int,^N,^N) { return p.v,p.p,p }
forward :: proc(p:^N) -> (int,^N,^N) { return parts(p) }
use :: proc(p:^N) { _,q,r:=forward(p); q.v=r.v }
""")
            subprocess.run(["odin", "check", tmp, "-no-entry-point"], cwd=ROOT, check=True)
            report = self.bench(tmp, "--parameters")
            self.assertIn("direct=1 read_only=2 unknown=0 indirect=0", report)
            self.assertIn("Write.p.v via_alias from=probe.forward[1]", report)
            self.assertIn("Read.v via_alias from=probe.forward[2]", report)
            trace = self.bench(tmp, "--parameter-trace:probe.use[0]")
            self.assertIn("probe.forward[0] Return result=1", trace)

    def test_return_alternatives_in_both_orders(self):
        types = "package probe\nNode :: struct {value:int, left,right:^Node}\n"
        choose = "choose :: proc(p:^Node,b:bool) -> ^Node { if b { return p.left }; return p.right }"
        write = "write :: proc(p:^Node,b:bool) { choose(p,b).value=3 }"
        paths = []
        with tempfile.TemporaryDirectory() as tmp:
            for decls in ((choose, write), (write, choose)):
                Path(tmp, "main.odin").write_text(types + "\n".join(decls))
                report = self.bench(tmp, "--parameters")
                paths.append([line.split()[1] for line in report.splitlines() if " Write." in line])
        self.assertCountEqual(paths[0], ["Write.left.value", "Write.right.value"])
        self.assertEqual(*paths)

    def test_return_wrappers_in_both_orders(self):
        # The worklist must also handle a return learned after its consumer.
        wrappers = ["id_0 :: proc(p:^int) -> ^int { return p }"]
        for i in range(1, 1001):
            wrappers.append(f"id_{i} :: proc(p:^int) -> ^int {{ return id_{i-1}(p) }}")
        wrappers.append("use :: proc(a,b:^int) { id_1000(a)^ = id_1000(b)^ }")
        with tempfile.TemporaryDirectory() as tmp:
            for decls in (wrappers, reversed(wrappers)):
                Path(tmp, "main.odin").write_text("package probe\n" + "\n".join(decls))
                report = self.bench(tmp, "--parameters")
                self.assertIn("direct=1 read_only=1002 unknown=0 indirect=0", report)
                self.assertIn("probe.use[0] a Direct", report)
                self.assertIn("probe.use[1] b Read_Only", report)
                self.assertIn("returned_paths=1001 return_projections=1002", report)

    def test_local_aliases_and_limits(self):
        root = ROOT / "tests/fixtures/state_aliases"
        for target in ("linux_amd64", "windows_amd64"):
            flag = f"-target:{target}"
            subprocess.run(["odin", "check", root, "-no-entry-point", flag], cwd=ROOT, check=True)
            log = self.bench(root, "--parameters", flag)
            self.assertIn("direct=38 read_only=14 unknown=5 indirect=2", log)
            self.assertIn("Read_Write.data[:][] via_alias", log)
            self.assertIn("Read via_alias unknown=Call", log)
            self.assertIn("largest_set=16 limited_inputs=1", log)
            self.assertEqual(self.bench(root, "--snapshot", flag), self.bench(root, "--snapshot-cached", flag))
        for shape, size in (("chain", 20), ("width", 8), ("width", 24)):
            for enabled in (False, True):
                with tempfile.TemporaryDirectory() as tmp:
                    root = Path(tmp)
                    count = aliases.generate(root, shape, size, enabled)
                    subprocess.run(["odin", "check", root, "-no-entry-point"], cwd=ROOT, check=True)
                    aliases.validate(self.exe, root, count, enabled)

    def test_deferred_using_contracts(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            source = ROOT / "tests/fixtures/state_aliases/main.odin"
            code = source.read_text()
            marker = "late_using :: proc"
            metadata = root / ".odviser" / "readonly.json"
            metadata.parent.mkdir()
            for saved in (False, True):
                with self.subTest(saved=saved):
                    annotated = code if saved else code.replace(marker, "// odviser:readonly p\n" + marker)
                    (root / "main.odin").write_text(annotated)
                    names = ["late_caller", "late_scoped"]
                    if saved:
                        names.append("late_using")
                    metadata.write_text(json.dumps([
                        dict(file="main.odin", package_name="state_aliases", procedure=name, parameter="p", input=1)
                        for name in names
                    ]))
                    check = subprocess.run([self.exe, root, "--check-readonly"], cwd=ROOT,
                                           text=True, capture_output=True)
                    self.assertEqual(check.returncode, 1, check.stderr)
                    origin = "saved  " if saved else ""
                    self.assertIn(f"Violated state_aliases.late_using(p)  {origin}Direct", check.stdout)
                    self.assertIn("Violated state_aliases.late_caller(p)  saved  Indirect", check.stdout)
                    self.assertIn("Verified state_aliases.late_scoped(p)  saved  Read_Only", check.stdout)
                    self.assertIn("contracts=3 verified=1 violated=2 unverified=0 invalid=0", check.stdout)

    def test_deferred_alias_scaling(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            count = 500
            (root / "main.odin").write_text(
                "package demo\nNode :: struct { v: int }\nwrite :: proc(p: ^Node) {\n"
                "local: Node\nq := &local\n" + "defer q.v += 1\n" * count + "q = p\n" * count + "}\n")
            stats = dict(item.split("=") for item in self.bench(root, "--parameter-timing").split())
            self.assertEqual(int(stats["stores"]), count)
            self.assertEqual(int(stats["limited_inputs"]), 0)
            # One receiver in one block. Each assignment should feed the defers once.
            self.assertLess(int(stats["alias_edges"]), 6 * count)

    def test_parameter_witness_and_declaration_order(self):
        root = ROOT / "tests/fixtures/state_calls"
        trace = self.bench(root, "--parameter-trace:state_calls.mixed[0]")
        self.assertIn("Direct hops=0 path=.value", trace)
        self.assertIn("Indirect hops=1 path=.value", trace)
        self.assertIn("Unknown hops=1", trace)
        self.assertIn("state_calls.opaque[0] unknown=Call", trace)
        with tempfile.TemporaryDirectory() as tmp:
            for seed in (None, 0, 17, 42):
                source = Path(tmp, str(seed))
                spec = effects.generate_effects(source, "diamond", 7, True, seed)
                calls.validate(self.exe, source, Path(tmp), spec)
                trace = self.bench(source, "--parameter-trace:state_graph.step_6[0]")
                names = [line.split()[1] for line in trace.splitlines()[2:]]
                self.assertEqual(names[1], "state_graph.left_6[0]")
                if seed is None:
                    original = names
                self.assertEqual(names, original)

    def test_generated_graphs(self):
        with tempfile.TemporaryDirectory() as tmp:
            for shape, count, far, hops in (("chain", 5, "step_3", 4), ("cycle", 5, "step_1", 4),
                                            ("diamond", 13, "step_3", 8), ("fanout", 6, "root", 2)):
                for writes in (False, True):
                    source = Path(tmp, f"{shape}-{writes}")
                    expected = effects.generate_effects(source, shape, 4, writes, seed=42)
                    self.assertEqual(len(expected), count)
                    self.assertEqual(expected[far]["hops"], hops if writes else None)
                    self.assertEqual(expected["leaf"]["label"], "Direct" if writes else "Read_Only")
                    self.assertEqual(expected[far]["label"], "Indirect" if writes else "Read_Only")
                    self.assertEqual(json.loads((source / "expected.json").read_text())["expected"], expected)
                    subprocess.run(["odin", "check", source, "-no-entry-point"], cwd=ROOT, check=True)
                    report = self.bench(source, "--parameters")
                    calls.validate(self.exe, source, Path(tmp), expected)
                    actual = calls.graph_report(report)
                    # Exhaustively enumerate simple paths, independently of
                    # the generator's reverse distance computation.
                    def paths(name, visited):
                        if name in visited:
                            return
                        if name == "leaf" and writes:
                            yield len(visited)
                        for callee in expected[name]["calls"]:
                            yield from paths(callee, visited | {name})

                    for name in expected:
                        distance = min(paths(name, set()), default=None)
                        label = "Read_Only" if distance is None else "Direct" if distance == 0 else "Indirect"
                        self.assertEqual((actual[name]["label"], actual[name]["hops"]), (label, distance))
                    capture = self.bench(source, "--snapshot")
                    self.assertEqual(capture.count("\nsite "), 1)
                    self.assertIn('"health" Ready '+("1 1" if writes else "0 1"), capture)
                    duplicate = source.with_name(source.name+"-again")
                    effects.generate_effects(duplicate, shape, 4, writes, seed=42)
                    self.assertEqual((source / "graph.odin").read_bytes(), (duplicate / "graph.odin").read_bytes())


if __name__ == "__main__":
    unittest.main()
