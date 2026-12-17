"""Build once, then time State on a fixed source snapshot and two known workloads."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import statistics
import subprocess
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools/memory_bench"))
from datasets import fingerprint, generate, snapshot
from monitor import MIB, measure, memory


def invoke(exe, source, work, options):
    cap = min(8192 * MIB, memory()[1] // 2)
    process = measure([exe, source, *options], work, 180, cap, 1536 * MIB)
    log = (work / "output.log").read_text(encoding="utf-8", errors="replace")
    if process["status"] != "ok":
        raise RuntimeError(f"{process}\n{log[:500]}")
    return process, log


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


def run(exe, path, lines, repeats, out, options=(), coverage=False, queries=False):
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
                # Each file contains 27 procedures. Every procedure uses 14
                # pointer fields twice, with 18 additional pointee accesses.
                procs = 27 * (lines // 1000)
                if counts != (46 * procs, 14 * procs, 0, 400):
                    raise ValueError(f"Record workload mismatch: {counts}")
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
            _, log = invoke(exe, source, work, [*options, "--coverage"])
            report = log[log.index("Scope:"):].strip()
            scope, counts, *details = report.splitlines()
            totals = {k: int(v) for k, v in (item.split("=") for item in counts.split())}
            print(report)
            print(json.dumps(dict(dataset=dataset, scope=scope, coverage=totals, details=details)), file=out)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--project", type=Path, default=ROOT / "src")
    parser.add_argument("--repeat", type=int, default=5)
    parser.add_argument("--target", help="project build target, e.g. linux_amd64")
    parser.add_argument("--define", action="append", default=[], metavar="NAME=VALUE")
    parser.add_argument("--collection", action="append", default=[], metavar="NAME=PATH",
                        help="relative paths resolve inside the project snapshot")
    parser.add_argument("--coverage", action="store_true", help="audit project assignments after timing")
    parser.add_argument("--queries", action="store_true", help="also time grouped State queries separately")
    args = parser.parse_args()
    if args.repeat < 1 or not args.project.is_dir():
        parser.error("Choose an existing project and a positive repeat count")
    options = [f"-target:{args.target}"] if args.target else []
    options.extend(f"-define:{item}" for item in args.define)
    options.extend(f"-collection:{item}" for item in args.collection)
    build = ROOT / "build/state-bench"
    build.mkdir(parents=True, exist_ok=True)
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
        run(exe, args.project, 0, args.repeat, out, options, args.coverage, args.queries)
        for lines in (10000, 100000):
            run(exe, args.project, lines, args.repeat, out, queries=args.queries)


if __name__ == "__main__":
    main()
