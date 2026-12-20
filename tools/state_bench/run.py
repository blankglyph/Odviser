"""Build once, then time State on a fixed source snapshot and two known workloads."""
import argparse
import gzip
import hashlib
from itertools import zip_longest
import json
import os
from pathlib import Path
import shutil
import statistics
import subprocess
import sys
import tempfile
import time

import pairs

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools/memory_bench"))
from datasets import fingerprint, generate, snapshot
from monitor import MIB, measure, memory


def invoke_file(exe, source, work, options):
    cap = min(8192 * MIB, memory()[1] // 2)
    process = measure([exe, source, *options], work, 180, cap, 1536 * MIB)
    log = work / "output.log"
    if process["status"] != "ok":
        with log.open(encoding="utf-8", errors="replace") as f:
            raise RuntimeError(f"{process}\n{f.read(500)}")
    return process, log


def invoke(exe, source, work, options):
    process, path = invoke_file(exe, source, work, options)
    return process, path.read_text(encoding="utf-8", errors="replace")


def sample(exe, source, work, options=()):
    process, log = invoke(exe, source, work, options)
    values = dict(item.split("=") for item in log.splitlines()[0].split())
    row = {k: float(v) if "." in v else int(v) for k, v in values.items()}
    return {**row, "peak_bytes": process["peak_bytes"], "cpu_ns": process["cpu_ns"]}


def grouped_sample(exe, source, work, options=()):
    _, log = invoke(exe, source, work, [*options, "--queries"])
    line = next(row for row in log.splitlines() if row.startswith("grouped_p95_us="))
    values = dict(item.split("=") for item in line.split())
    return {k: float(v) if "." in v else int(v) for k, v in values.items()}


def check_records(lines, counts):
    # 27 procedures/file, each with 14 pointer fields read twice and 18 pointee accesses.
    procs = 27 * (lines // 1000)
    if counts != (46 * procs, 14 * procs, 0, 400):
        raise ValueError(f"Record workload mismatch: {counts}")


def coverage_report(exe, source, work, options):
    _, log = invoke(exe, source, work, [*options, "--coverage"])
    scope, counts, *details = log[log.index("Scope:"):].strip().splitlines()
    totals = {k: int(v) for k, v in (item.split("=") for item in counts.split())}
    return dict(scope=scope, coverage=totals, details=details)


def parameter_samples(exe, source, work, options, out, label, dataset, repeats):
    # Phase 0 has no parameter API. Profile only the new executable here.
    # Paired index, peak and direct-query times never include this instrumentation.
    rows = []
    timing = ("collect_ms", "publish_ms", "parameter_p95_us")
    for i in range(repeats + 2):
        _, log = invoke(exe, source, work, [*options, "--parameter-timing"])
        fields = dict(item.split("=") for item in log.splitlines()[0].split())
        row = {k: float(v) if "." in v else int(v) for k, v in fields.items()}
        if i == 0 and "solve_ms" in row:
            timing += ("solve_ms",)
        if i == 0 and "propagation_ms" in row:
            timing += ("propagation_ms", "explanation_p95_us")
        if row.get("facts") != row.get("queue_visits"):
            raise ValueError(f"Unprocessed parameter facts: {row}")
        if row["formals"] != row["direct"] + row.get("indirect", 0) + row["read_only"] + row["unknown"]:
            raise ValueError(f"Inconsistent parameter labels: {row}")
        if row["lookups"] != (200 if row["formals"] else 0):
            raise ValueError(f"Incomplete parameter lookup batch: {row}")
        counts = {k: v for k, v in row.items() if k not in timing}
        if i and counts != previous:
            raise ValueError(f"Parameter counters changed: {previous} vs {counts}")
        previous = counts
        pairs.emit(out, workload=label+"-parameters", dataset=dataset, repeat=i+1,
                   warmup=i<2, parameters=row)
        if i >= 2:
            rows.append(row)
    medians = {key: statistics.median(r[key] for r in rows) for key in timing}
    if not counts["formals"]:
        medians["parameter_p95_us"] = None
        if "explanation_p95_us" in medians:
            medians["explanation_p95_us"] = None
    pairs.emit(out, workload=label+"-parameters", dataset=dataset, parameter_medians=medians, **counts)
    print(label, counts, medians, flush=True)


def run(exe, path, lines, repeats, out, options=(), coverage=False, queries=False, parameters=False):
    with tempfile.TemporaryDirectory(prefix="odviser-state-") as td:
        work = Path(td)
        source = work / "source"
        source.mkdir()
        if lines:
            generate(source, "records", lines)
        else:
            snapshot(path, source)
        dataset = fingerprint(source)
        results = []
        for i in range(repeats):
            row = sample(exe, source, work, options)
            counts = tuple(row[k] for k in ("sites", "targets", "gaps", "hits"))
            if i and counts != previous:
                raise ValueError(f"Non-deterministic State counts: {previous} vs {counts}")
            previous = counts
            if lines:
                check_records(lines, counts)
            print(json.dumps(dict(dataset=dataset, repeat=i+1, **row)), file=out, flush=True)
            results.append(row)
        print(f"{dataset['lines']} lines, {repeats} runs, {counts[0]} sites, {counts[2]} gaps")
        for key in ("catalog_ms", "state_ms", "retained_bytes", "peak_bytes", "query_p95_us"):
            values = [row[key] for row in results]
            print(f"  {key} {statistics.median(values):g} [{min(values):g}, {max(values):g}]")
        if queries:
            # Keep allocations from result grouping out of peak index measurements.
            groups = []
            for i in range(repeats):
                row = grouped_sample(exe, source, work, options)
                if row["rejected"] or row["grouped_hits"] != previous[-1]:
                    raise ValueError(f"Grouped queries differ from raw samples: {row} vs {previous}")
                groups.append(row)
                print(json.dumps(dict(dataset=dataset, repeat=i+1, **row)), file=out, flush=True)
            for key in ("grouped_p95_us", "large_p95_us", "large_hits"):
                values = [row[key] for row in groups]
                print(f"  {key} {statistics.median(values):g} [{min(values):g}, {max(values):g}]")
        if coverage:
            # The independent syntax walk would distort CPU and peak RSS samples.
            report = coverage_report(exe, source, work, options)
            counts = " ".join(f"{key}={value}" for key, value in report["coverage"].items())
            print(report["scope"], counts, *report["details"], sep="\n")
            pairs.emit(out, dataset=dataset, **report)
        if parameters:
            label = f"records-{lines}" if lines else "project"
            parameter_samples(exe, source, work, options, out, label, dataset, repeats)


def check_snapshots(exes, source, work, options, output):
    """Save one reference, check both catalogs per binary, keep the first failure."""
    # Stream captures so later small child processes do not inherit a high
    # RSS from a Python process holding multiple full-project dumps.
    digest = hashlib.sha256()
    counts = {b"site": 0, b"query": 0, b"hit": 0, b"gap": 0}
    for side, exe in zip(("baseline", "candidate"), exes):
        for mode in ("--snapshot", "--snapshot-cached"):
            _, path = invoke_file(exe, source, work, [*options, mode])
            with path.open("rb") as actual:
                if not actual.readline().startswith(b"State-v1 ready=true "):
                    raise ValueError(f"{exe} did not produce a State snapshot")
                actual.seek(0)
                if side == "baseline" and mode == "--snapshot":
                    with gzip.open(output, "wb") as reference:
                        for row in actual:
                            digest.update(row)
                            reference.write(row)
                            key = row.partition(b" ")[0]
                            if key in counts:
                                counts[key] += 1
                else:
                    with gzip.open(output, "rb") as reference:
                        for line, (a, b) in enumerate(zip_longest(reference, actual), 1):
                            if a != b:
                                bad = output.with_suffix(".mismatch.txt")
                                shutil.copyfile(path, bad)
                                raise ValueError(f"{side} {mode} differs at line {line}: {output} vs {bad}")
    return dict(snapshot=output.name, sha256=digest.hexdigest(), sites=counts[b"site"],
                targets=counts[b"query"], occurrences=counts[b"hit"], gaps=counts[b"gap"])


def compare(exes, args, options, out, lines=0, label="project"):
    with tempfile.TemporaryDirectory(prefix="odviser-state-") as td:
        work = Path(td)
        source = work / "source"
        source.mkdir()
        if lines:
            label = f"records-{lines}"
            generate(source, "records", lines)
        else:
            snapshot(args.project, source)
        dataset = fingerprint(source)
        capture = Path(out.name).with_suffix(f".{label}.txt.gz")
        checks = check_snapshots(exes, source, work, options, capture)
        pairs.emit(out, workload=label, dataset=dataset, equivalence=checks)
        print(label, checks, flush=True)
        fixed = {}

        def stable(row, keys):
            for key in keys:
                if fixed.setdefault(key, row[key]) != row[key]:
                    raise ValueError(f"{label}: {key} changed: {fixed[key]} vs {row[key]}")
            return row

        def index(exe):
            row = sample(exe, source, work, options)
            keys = ("sites", "targets", "gaps", "hits")
            if lines:
                check_records(lines, tuple(row[key] for key in keys))
            return stable(row, keys)

        def grouped(exe):
            row = grouped_sample(exe, source, work, options)
            if row["rejected"] or row["grouped_hits"] != fixed["hits"]:
                raise ValueError(f"Grouped queries differ from raw samples: {row}")
            return stable(row, ("grouped_hits", "grouped_writers", "large_hits"))

        pairs.measure_pairs(out, exes, label, dataset, args.repeat, index,
                            ("catalog_ms", "state_ms", "retained_bytes", "peak_bytes", "cpu_ns", "query_p95_us"))
        if args.queries:
            pairs.measure_pairs(out, exes, label+"-queries", dataset, args.repeat, grouped,
                                ("grouped_p95_us", "large_p95_us"))
        if args.coverage and not lines:
            for side, exe in enumerate(exes):
                report = coverage_report(exe, source, work, options)
                pairs.emit(out, workload=label, dataset=dataset, side=side, **report)
                stable(report["coverage"], report["coverage"])
        if args.parameters:
            parameter_samples(exes[1], source, work, options, out, label, dataset, args.repeat)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--project", type=Path, default=ROOT / "src")
    parser.add_argument("--project-only", action="store_true", help="skip generated 10k and 100k record controls")
    parser.add_argument("--repeat", type=int, help="measured runs (default 5, 10 pairs with --compare)")
    parser.add_argument("--target", help="project build target, e.g. linux_amd64")
    parser.add_argument("--define", action="append", default=[], metavar="NAME=VALUE")
    parser.add_argument("--collection", action="append", default=[], metavar="NAME=PATH",
                        help="relative paths resolve inside the project snapshot")
    parser.add_argument("--coverage", action="store_true", help="audit project assignments after timing")
    parser.add_argument("--queries", action="store_true", help="also time grouped State queries separately")
    parser.add_argument("--parameters", action="store_true", help="profile parameter summaries separately (candidate only in paired mode)")
    pairs.arguments(parser)
    args = parser.parse_args()
    exes = pairs.binaries(parser, args)
    if args.repeat is None:
        args.repeat = 10 if exes else 5
    if args.repeat < 1 or not args.project.is_dir():
        parser.error("Choose an existing project and a positive repeat count")
    options = [f"-target:{args.target}"] if args.target else []
    options.extend(f"-define:{item}" for item in args.define)
    options.extend(f"-collection:{item}" for item in args.collection)
    controls = () if args.project_only else (10000, 100000)
    build = ROOT / "build/state-bench"
    build.mkdir(parents=True, exist_ok=True)
    if exes:
        path = build / f"engine-pairs-{time.time_ns()}.jsonl"
        print(path, flush=True)
        with path.open("x", encoding="utf-8") as out:
            pairs.header(out, exes, args, options=options, target=args.target or "host",
                         scope="active project, tests and dependencies excluded")
            compare(exes, args, options, out)
            for lines in controls:
                compare(exes, args, [], out, lines)
        return
    exe = build / ("state-bench.exe" if os.name == "nt" else "state-bench")
    subprocess.run(["odin", "build", "tools/state_bench", "-o:speed", f"-out:{exe}"],
                   cwd=ROOT, check=True)
    path = build / f"samples-{time.time_ns()}.jsonl"
    print(path, flush=True)
    with path.open("x", encoding="utf-8") as out:
        metadata = dict(compiler=subprocess.check_output(["odin", "version"], text=True).strip(),
                        binary=hashlib.sha256(exe.read_bytes()).hexdigest(),
                        project=str(args.project.resolve()), flags=["-o:speed"])
        if options:
            metadata["options"] = options
        print(json.dumps(metadata), file=out)
        run(exe, args.project, 0, args.repeat, out, options, args.coverage, args.queries, args.parameters)
        for lines in controls:
            run(exe, args.project, lines, args.repeat, out, queries=args.queries, parameters=args.parameters)


if __name__ == "__main__":
    main()
