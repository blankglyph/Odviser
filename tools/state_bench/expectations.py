"""Time saved read-only checks and review actions on disposable projects."""
import argparse
import hashlib
import json
from pathlib import Path
from statistics import quantiles
import tempfile
import time

import desktop
import pairs
import run


def generate(root, count):
    """Equal numbers of reads, direct writes, indirect writes and opaque calls."""
    lines = ["package stress", "Row :: struct { value:int }", "set :: proc(p:^Row) { p.value=1 }"]
    items = []
    for i in range(count):
        body = ("_=p.value", "p.value=1", "set(p)", "f(p)")[i % 4]
        name = f"probe_{i}"
        lines.append(f"{name} :: proc(p:^Row,f:proc(^Row)) {{ {body} }}")
        items.append(dict(file="main.odin", package_name="stress", procedure=name, parameter="p", input=1))
    (root / "main.odin").write_text("\n".join(lines) + "\n", encoding="utf-8")
    return json.dumps(items, indent=2).encode()


def measure_cli(out, exe, project, work, count, repeat):
    data = generate(project, count)
    dataset = run.fingerprint(project)
    dataset.update(expectations=count, metadata_bytes=len(data), metadata_sha256=hashlib.sha256(data).hexdigest())
    metadata = project / ".odviser" / "readonly.json"
    metadata.parent.mkdir()

    def measure(enabled):
        if enabled:
            metadata.write_bytes(data)
        else:
            metadata.unlink(missing_ok=True)
        stats = run.measure([exe, project, "--check-readonly"], work, 120, 8192 * run.MIB, 1536 * run.MIB)
        n = count if enabled else 0
        expected = f"contracts={n} verified={n//4} violated={n//2} unverified={n//4} invalid=0"
        with (work / "output.log").open(encoding="utf-8") as log:
            last = ""
            for line in log:
                last = line.strip()
        if stats["exit_code"] != int(enabled) or last != expected:
            raise RuntimeError(f"Unexpected contract check {stats}, {last}")
        return {k: stats[k] for k in ("cpu_ns", "peak_bytes", "wall_ns")}

    pairs.measure_pairs(out, (False, True), "saved-contracts", dataset, repeat, measure,
                        ("cpu_ns", "peak_bytes", "wall_ns"))


def measure_edits(out, exe, project, repeat):
    dataset = run.fingerprint(project)
    for mode in ("ready", "cached"):
        rows = []
        for i in range(repeat + 2):
            row = desktop.measure_desktop(exe, project, mode, "expectations")
            if row["builds"] != 1 or row["queries"] != 2:
                raise RuntimeError(f"Unexpected State lifecycle {row}")
            pairs.emit(out, workload=mode, dataset=dataset, warmup=i < 2, repeat=i+1, editing=row)
            if i >= 2:
                rows.append(row)
        summary = {k: quantiles([r[k] for r in rows], method="inclusive")
                   for k in ("first_label_ms", "save_ms", "review_ms", "remove_ms")}
        pairs.emit(out, workload=mode, quartiles_ms=summary)
        print(mode, summary, flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--engine", type=Path, required=True)
    parser.add_argument("--desktop", type=Path, required=True)
    parser.add_argument("--revision", required=True)
    parser.add_argument("--project", type=Path, required=True, help="Frozen Odviser src containing engine.body_input")
    parser.add_argument("--count", type=int, default=10000)
    parser.add_argument("--repeat", type=int, default=10)
    args = parser.parse_args()
    if args.count <= 0 or args.count % 4 or args.repeat < 2:
        parser.error("Choose a positive multiple of four inputs and at least two repetitions")
    build = run.ROOT / "build/state-bench"
    build.mkdir(parents=True, exist_ok=True)
    path = build / f"expectations-{time.time_ns()}.jsonl"
    print(path, flush=True)
    with tempfile.TemporaryDirectory(prefix="odviser-expectations-") as tmp, path.open("x") as out:
        work = Path(tmp)
        stress, source = work / "stress", work / "source"
        stress.mkdir()
        source.mkdir()
        run.snapshot(args.project, source)
        args.revisions = [args.revision] * 2
        pairs.header(out, [args.engine, args.desktop], args, target="host", renderer="software",
                     comparison="Same engine with absent and populated .odviser/readonly.json")
        measure_cli(out, args.engine.resolve(), stress, work, args.count, args.repeat)
        measure_edits(out, args.desktop.resolve(), source, args.repeat)


if __name__ == "__main__":
    main()
