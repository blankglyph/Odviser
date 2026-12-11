"""Paired resident refresh on a pinned 18B.5 corpus and shared producers."""
import argparse
import json
from pathlib import Path
import tempfile

import contributions
import generations
import rows
from datasets import SHAPES

BASE = "a732bd8"
LATE = {
    "codec-late": ("blocks.odin", b"encoded,alloc_error2:=make([]u8,capacity)", b"encoded,alloc_error2:=make([]u8,capacity+1)"),
    "ui-late": ("widgets.odin", b"direction:=0", b"direction:=1"),
    "optics-late": ("workspace.odin", b"v>900", b"v>901"),
}
CASES = (*SHAPES, "fan", "early-call", "ui", *contributions.EXTERNAL, *LATE, "engine")


def prepare(folder, case, engine):
    if case in LATE:
        project = case.split("-")[0]
        path = rows.ROOT/"src/ui" if project == "ui" else contributions.EXTERNAL[project][0]
        rows.snapshot(path, folder/"source")
        name, old, new = LATE[case]
        target = folder/"source"/name
        original = target.read_bytes()
        assert original.count(old) == 1
        (folder/"replacement").write_bytes(original.replace(old, new))
        return target, original
    if case not in SHAPES and case not in ("fan", "early-call"):
        return generations.prepare(folder, case, engine)
    source = folder/"source"
    source.mkdir()
    if case == "fan":
        target = source/"a.odin"
        lines = ["package corpus", "sink :: proc(p: ^int) -> ^int { return p }"]
        lines += [f"use{i} :: proc(p: ^int) -> ^int {{ return sink(p) }}" for i in range(1500)]
        target.write_bytes(("\n".join(lines)+"\n").encode())
        old, new = b"return sink(p)", b"return p      "
    else:
        rows.generate(source, "connected" if case == "early-call" else case, 2000)
        target = sorted(source.glob("part*.odin"))[0 if case == "early-call" else -1]
        old, new = {
            "shared": (b"defer free(p, a)", b"p^ = n"),
            "stores": (b"free(q)", b"q^ = 1"),
            "guards": (b"free(p)", b"p^ = 1"),
            "callers": (b"free(a)", b"a^ = 1"),
            "receivers": (b"free(c.p)", b"c.p^ = 1"),
            "allocators": (b"relay_1(context.temp_allocator)", b"relay_1(context.allocator)"),
            "early-call": (b"step_0(n, p)", b"step_1(n, p)"),
        }.get(case, (b"defer free(p)", b"p^ = n"))
    original = target.read_bytes()
    pos = original.index(old) if case == "early-call" else original.rindex(old)
    changed = original[:pos]+new.ljust(len(old))+original[pos+len(old):]
    (folder/"replacement").write_bytes(changed)
    return target, original


def trials(root, binaries, cases, repeat, out):
    engine = binaries["base"].parent/"src/engine"
    print(json.dumps(dict(hardware=rows.hardware(), base=BASE, flags=rows.FLAGS)), file=out)
    incomplete = False
    for case in cases:
        ref = None
        for i in range(repeat):
            for mode in (list(binaries)[::-1] if i%2 else binaries):
                with tempfile.TemporaryDirectory(dir=root) as tmp:
                    d = Path(tmp)
                    args = prepare(d, case, engine)
                    before = rows.fingerprint(d/"source")
                    try:
                        run = rows.run(binaries[mode], d, *args)
                    except RuntimeError as exc:
                        if not any(tag in str(exc) for tag in ("timeout", "memory_guard", "insufficient headroom")):
                            raise
                        print(json.dumps(dict(case=case, mode=mode, trial=i, before=before,
                                              guard=str(exc)[:200])), file=out, flush=True)
                        incomplete = True
                        print(case, i, mode, "guard", flush=True)
                        continue
                    after = rows.fingerprint(d/"source")
                    if ref:
                        assert (before, after) == ref[:2]
                        for j, phase in enumerate(("initial", "edited")):
                            assert ref[2]["scans"][j][1] == run["scans"][j][1]
                            assert not rows.compare_cache(ref[2][phase], run[phase])
                    else:
                        ref = before, after, run
                    result = generations.sample(run)
                    for phase in ("initial", "edited"):
                        r = run[phase]
                        rec = result[phase]
                        c = r["counts"]
                        assert c["graph_emitted"]+c["partition_edges"]+c["external_shared"] == r["edges"]
                        rec["counts"].update({k:v for k,v in c.items() if k.startswith(("graph_", "body_", "connected_", "group_"))})
                        rec["times"].update({k:v for k,v in r["times_ns"].items() if k.startswith(("group_", "field_", "points_", "row_"))})
                    print(json.dumps(dict(case=case, mode=mode, trial=i, before=before, after=after, **result)), file=out, flush=True)
                    print(case, i, mode, c["body_walks"], c["group_hits"], c.get("connected_edges"), round(result["edited"]["publish"]/1e6), flush=True)
    if incomplete:
        raise SystemExit("Incomplete pairs. Inspect guard records and repeat affected cases.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cases", nargs="+", choices=CASES, default=CASES)
    parser.add_argument("--repeat", type=int, default=2)
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--verify", action="store_true")
    args = parser.parse_args()
    rows.BUILD.mkdir(exist_ok=True, parents=True)
    with (rows.BUILD/"runner.lock").open("w+b") as lock, tempfile.TemporaryDirectory() as tmp:
        rows.lock_file(lock)
        root = Path(tmp)
        if args.verify:
            rows.FLAGS = ["-o:minimal", "-define:ODVISER_MEMORY_BENCH=true"]
            if rows.WINDOWS:
                rows.FLAGS.append("-extra-linker-flags:/STACK:33554432")
        binaries = {}
        for mode in ("base", "connected"):
            folder = root/mode
            folder.mkdir()
            if mode == "connected":
                rows.FLAGS = [*rows.FLAGS, "-define:ODVISER_MEMORY_CONNECTED=true"]
            binaries[mode] = rows.build(folder, BASE if mode == "base" else None,
                                        identity=True, verify_graph=args.verify)
        with args.output.open("x") as out:
            trials(root, binaries, args.cases, args.repeat, out)


if __name__ == "__main__":
    main()
