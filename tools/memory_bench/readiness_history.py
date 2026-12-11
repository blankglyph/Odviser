"""Release edit history and process-cold disk reopen on the five evaluation builds."""
import argparse
import json
from pathlib import Path
import shutil
import tempfile

import incremental
import readiness
import rows


def history(source, lines):
    yield from incremental.edits(source, lines, "scale")
    shared = source/"shared.odin"
    body = shared.read_bytes()
    old = b"return new(int, context.temp_allocator)"
    assert body.count(old) == 1
    shared.write_bytes(body.replace(old, b"p:=new(int, context.temp_allocator); p^=7; return p"))
    yield "shared-callee"
    extra = source/"transfer.odin"
    extra.write_bytes(b"package corpus\nheld: ^int\nadopt :: proc(p: ^int) { held = p }\n"
                      b"transfer :: proc() { p:=make_shared(); adopt(p) }\n")
    yield "add-procedures"
    transfer = extra.read_bytes()
    extra.write_bytes(transfer.replace(b"adopt(p)", b"free(p) "))
    yield "local-release"
    extra.write_bytes(transfer)
    yield "restore-transfer"
    extra.unlink()
    yield "remove-procedures"
    for i in range(6):
        # A removed and reinserted release changes the last caller's ownership.
        path = sorted(source.glob("part_*.odin"))[-1]
        before, after = (b"free(r.p)", b"r.p^ = 1 ") if i % 2 == 0 else (b"r.p^ = 1 ", b"free(r.p)")
        data = path.read_bytes()
        assert data.count(before) == 1
        path.write_bytes(data.replace(before, after))
        yield f"toggle-{i}"


def stage(folder, lines):
    root = folder/"source"
    root.mkdir()
    edits = folder/"edits"
    edits.mkdir()
    args, datasets = [], {}
    with tempfile.TemporaryDirectory(dir=folder) as tmp:
        model = Path(tmp)
        previous = {}
        for label in history(model, lines):
            current = {p.name:p.read_bytes() for p in model.glob("*.odin")}
            if label == "initial":
                rows.snapshot(model, root)
            else:
                for name in sorted(previous.keys() - current.keys()):
                    args.append("-"+name)
                for name, data in sorted(current.items()):
                    if previous.get(name) != data:
                        (edits/str(len(args))).write_bytes(data)
                        args.append("+"+name)
            args.append("!"+label)
            datasets[label] = rows.fingerprint(model)
            previous = current
    return args, datasets


def observe(exe, folder, args, mode):
    cap = min(6144*rows.MIB, int(rows.memory()[1]*.72))
    if cap < 512*rows.MIB or shutil.disk_usage(folder).free < 2048*rows.MIB:
        raise RuntimeError("insufficient headroom")
    run = rows.measure([exe, *args], folder, 240, cap, 1700*rows.MIB)
    lines = (folder/"output.log").read_text(errors="replace").splitlines()
    if run["status"] != "ok":
        raise RuntimeError(f"{run}: {lines[-2:]!s}"[:800])
    expected = [a[1:] for a in args if a.startswith("!")]
    records = {}
    for line in lines:
        key, _, value = line.partition(" ")
        if key == "STEP":
            rec = records[value] = {}
        elif key == "ODVISER_BENCH":
            report = json.loads(value)
            rec.update((k,v) for k,v in report.items() if k not in ("searches", "calls", "omitted_searches"))
        elif key == "ROW_SCAN":
            rec["scan_digest"] = value.split()[1]
        elif key in ("PUBLISHED", "RETIRE", "ARENA_DROP"):
            rec[key.lower()+"_ns"] = int(value)
    assert list(records) == expected
    for label, rec in records.items():
        hit = label in ("unchanged", "comment", "reopen") and mode != "clean"
        if rec["errors"] or rec["cache_hit"] != hit or bool(rec["counts"]["memory_saves"]) == hit:
            raise ValueError((mode, label, rec["errors"], rec["cache_hit"], rec["counts"]["memory_saves"]))
    run.update(steps=records, cache_bytes=sum(p.stat().st_size for p in (folder/"work").rglob("*.bin")))
    return run


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--lines", type=int, default=10000)
    p.add_argument("--output", type=Path, required=True)
    args = p.parse_args()
    rows.BUILD.mkdir(parents=True, exist_ok=True)
    with (rows.BUILD/"runner.lock").open("w+b") as lock, tempfile.TemporaryDirectory() as tmp:
        rows.lock_file(lock)
        root = Path(tmp)
        bins = readiness.build_all(root, history=True)
        reference = {}
        identity = None
        differences = False
        with args.output.open("x", encoding="utf8") as out:
            def emit(record):
                print(json.dumps(record, separators=(",", ":")), file=out, flush=True)
            emit(dict(hardware=rows.hardware(), modes=readiness.MODES, lines=args.lines,
                      source=rows.fingerprint(rows.ROOT/"src"), flags=rows.FLAGS))
            for trial in range(2):
                for mode in (list(bins) if trial else list(reversed(bins))):
                    with tempfile.TemporaryDirectory(dir=root) as d:
                        folder = Path(d)
                        edits, datasets = stage(folder, args.lines)
                        if identity is None:
                            identity = datasets
                            emit(dict(datasets=datasets))
                        assert datasets == identity
                        (folder/"work").mkdir()
                        for name, operations in (("history", edits), ("restart", ["!reopen"])):
                            run = observe(bins[mode], folder, operations, mode)
                            diff = {}
                            for label, rec in run["steps"].items():
                                if label not in reference:
                                    assert mode == "clean"
                                    reference[label] = rec
                                ref = reference[label]
                                keys = rows.compare_cache(ref, rec)
                                if ref["scan_digest"] != rec["scan_digest"]:
                                    keys.append("ordered_graph_digest")
                                if keys:
                                    diff[label] = keys
                            differences |= bool(diff) and mode in ("resident", "ordinary", "clean")
                            emit(dict(trial=trial, mode=mode, process=name, structural_difference=diff, **run))
                            print(trial, mode, name, len(run["steps"]), diff, flush=True)
        if differences:
            raise SystemExit(2)


if __name__ == "__main__":
    main()
