"""Compare isolated 18A, 18B, 18B.4 and current cold/edited graph lifetimes."""
import argparse
import json
from pathlib import Path
import tempfile

import contributions
import rows

REVISIONS = {"18A": "e5676a2", "18B": "94b7d74", "18B.4": "28217e4", "18B.5": None}


def sample(run):
    record = dict(peak=run["peak_bytes"], cache=run["cache_bytes"],
                  retire=run["retire_ns"][1], teardown=run["arena_drop_ns"])
    for j, phase in enumerate(("initial", "edited")):
        r = run[phase]
        counts = r["counts"]
        storage = r["storage"]
        keep = ("row_", "rows_", "graph_temp", "partition_", "graph_arcs")
        record[phase] = dict(
            publish=run["published_ns"][j], retained=r["retained_rss_bytes"],
            scan=run["scans"][j], values=r["values"], edges=r["edges"], limits=r["limits"],
            storage={k: v for k, v in storage.items() if k not in ("root", "rss_after_index", "rss_after_overview")},
            counts={k: v for k, v in counts.items() if k.startswith(keep)},
            times={k: r["times_ns"].get(k, 0) for k in
                   ("index", "row_freeze", "memory_save", "linking", "procedures", "overview")})
        if "row_forward_bytes" in counts:
            assert counts["row_forward_bytes"] + counts["row_reverse_bytes"] == counts["row_bytes"]
            assert counts["row_pool_used"] <= counts["row_pool_reserved"]
    return record


def prepare(folder, case, source):
    if case == "engine":
        # Keep engine source identical even when the working tree changes.
        rows.snapshot(source, folder/"source")
        target = folder/"source/memory_leaf.odin"
        original = target.read_bytes()
        changed = original.replace(b"depth>16", b"depth>17", 1)
        assert changed != original
        (folder/"replacement").write_bytes(changed)
        return target, original
    if case.isdecimal():
        rows.CASES["early"] = int(case)
        case = "early"
    return contributions.populate(folder, case)


def trials(root, binaries, cases, repeat, out):
    source = binaries["18B.4"].parent/"src/engine"
    print(json.dumps(dict(flags=rows.FLAGS, hardware=rows.hardware(), revisions=REVISIONS,
                          sources={k: rows.fingerprint(v.parent/"src") for k, v in binaries.items()})),
          file=out, flush=True)
    for case in cases:
        expected = None
        for iteration in range(repeat):
            order = list(binaries)
            if iteration % 2:
                order.reverse()
            for mode in order:
                with tempfile.TemporaryDirectory(dir=root) as tmp:
                    folder = Path(tmp)
                    target, original = prepare(folder, case, source)
                    before = rows.fingerprint(folder/"source")
                    try:
                        run = rows.run(binaries[mode], folder, target, original)
                    except RuntimeError as exc:
                        if not any(k in str(exc) for k in ("memory_guard", "timeout", "insufficient headroom")):
                            raise
                        print(json.dumps(dict(case=case, iteration=iteration, mode=mode,
                                              guard=str(exc)[:180])), file=out, flush=True)
                        print(case, iteration, mode, "guard", flush=True)
                        continue
                    after = rows.fingerprint(folder/"source")
                    if expected:
                        assert (before, after) == expected[:2]
                    if mode in ("18B.4", "18B.5"):
                        if expected:
                            for j, phase in enumerate(("initial", "edited")):
                                if (rows.compare_cache(expected[2][phase], run[phase]) or
                                        expected[2]["scans"][j][1] != run["scans"][j][1]):
                                    raise ValueError((case, iteration, mode, phase, "graph or overview drift"))
                        expected = before, after, run
                    data = sample(run)
                    print(json.dumps(dict(case=case, iteration=iteration, mode=mode, before=before,
                                          after=after, **data), separators=(",", ":")), file=out, flush=True)
                    print(case, iteration, mode, data["peak"]//rows.MIB, data["edited"]["retained"]//rows.MIB,
                          round(data["edited"]["publish"]/1e6), flush=True)


def verify(root, cases):
    # Checked execution, deliberately separate from timed trials.
    saved = rows.FLAGS
    try:
        rows.FLAGS = ["-o:minimal", "-define:ODVISER_MEMORY_BENCH=true"]
        if rows.WINDOWS:
            rows.FLAGS.append("-extra-linker-flags:/STACK:33554432")
        exe = rows.build(root, None, identity=True, verify_graph=True)
        for case in cases:
            with tempfile.TemporaryDirectory(dir=root) as tmp:
                d = Path(tmp)
                run = rows.run(exe, d, *prepare(d, case, root/"src/engine"))
                print(case, "checked both generations", run["edited"]["edges"], flush=True)
    finally:
        rows.FLAGS = saved


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--repeat", type=int, default=3)
    p.add_argument("--cases", nargs="+", default=["100000", "engine"],
                   choices=["scale", "engine", "ui", "aliases", "connected", "recursive", *contributions.EXTERNAL,
                            *map(str, contributions.SIZES)])
    p.add_argument("--recent", action="store_true", help="Only 18B.4 and current")
    action = p.add_mutually_exclusive_group(required=True)
    action.add_argument("--output", type=Path)
    action.add_argument("--verify", action="store_true", help="Compare every bound arc with a clean checked build")
    args = p.parse_args()
    if args.repeat < 1:
        p.error("repeat must be positive")
    rows.BUILD.mkdir(exist_ok=True, parents=True)
    with (rows.BUILD/"runner.lock").open("w+b") as lock, tempfile.TemporaryDirectory() as tmp:
        rows.lock_file(lock)
        root = Path(tmp)
        if args.verify:
            verify(root, args.cases)
            return
        binaries = {}
        for mode, rev in REVISIONS.items():
            if args.recent and mode in ("18A", "18B"):
                continue
            folder = root/mode
            folder.mkdir()
            binaries[mode] = rows.build(folder, rev, resident=mode != "18A", identity=True)
        with args.output.open("x") as out:
            trials(root, binaries, args.cases, args.repeat, out)


if __name__ == "__main__":
    main()
