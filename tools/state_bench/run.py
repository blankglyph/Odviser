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


def sample(exe, source, work):
    cap = min(8192 * MIB, memory()[1] // 2)
    process = measure([exe, source], work, 180, cap, 1536 * MIB)
    log = (work / "output.log").read_text(encoding="utf-8", errors="replace")
    if process["status"] != "ok":
        raise RuntimeError(f"{process}\n{log[:500]}")
    values = dict(item.split("=") for item in log.splitlines()[0].split())
    row = {k: float(v) if "." in v else int(v) for k, v in values.items()}
    return {**row, "peak_bytes": process["peak_bytes"], "cpu_ns": process["cpu_ns"]}


def run(exe, path, lines, repeats, out):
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
            row = sample(exe, source, work)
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


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--project", type=Path, default=ROOT / "src")
    parser.add_argument("--repeat", type=int, default=5)
    args = parser.parse_args()
    if args.repeat < 1 or not args.project.is_dir():
        parser.error("Choose an existing project and a positive repeat count")
    build = ROOT / "build/state-bench"
    build.mkdir(parents=True, exist_ok=True)
    exe = build / ("state-bench.exe" if os.name == "nt" else "state-bench")
    subprocess.run(["odin", "build", "tools/state_bench", "-o:speed", f"-out:{exe}"],
                   cwd=ROOT, check=True)
    path = build / f"samples-{time.time_ns()}.jsonl"
    print(path, flush=True)
    with path.open("x", encoding="utf-8") as out:
        print(json.dumps(dict(compiler=subprocess.check_output(["odin", "version"], text=True).strip(),
                              binary=hashlib.sha256(exe.read_bytes()).hexdigest(),
                              project=str(args.project.resolve()), flags=["-o:speed"])), file=out)
        for lines in (0, 10000, 100000):
            run(exe, args.project, lines, args.repeat, out)


if __name__ == "__main__":
    main()
