"""Five-way release evaluation of the Phase 18B resident graph."""
import argparse
import hashlib
import json
from pathlib import Path
import tempfile

import connected
import rows
from datasets import SIZES


MODES = {
    "18A": ("e5676a2", False),
    "18B": ("94b7d74", True),
    "resident": (None, True),
    "ordinary": (None, False),
    "clean": ("clean", False),
}
CASES = (*connected.CASES, "odviser", *map(str, SIZES), "hot-callee")
STAGES = ("initial", "edited")


def input_sources(root, revision):
    if not revision:
        return rows.ROOT/"src"
    folder = root/"inputs"
    folder.mkdir()
    rows.stage_sources(folder, revision)
    # Preserve checkout line endings on unchanged files. They affect source
    # offsets and cache keys. Never copy a locally edited body into a pin.
    source = folder/"src"
    for path in source.rglob("*.odin"):
        local = rows.ROOT/"src"/path.relative_to(source)
        if local.is_file():
            data = local.read_bytes()
            if data.replace(b"\r\n", b"\n") == path.read_bytes():
                path.write_bytes(data)
    return source


def prepare(folder, case, source=rows.ROOT/"src"):
    if case == "odviser":
        rows.snapshot(source, folder/"source")
        target = folder/"source/engine/memory_leaf.odin"
        original = target.read_bytes()
        old, new = b"depth>16", b"depth>17"
    elif case == "hot-callee":
        target, original = connected.prepare(folder, "fan", None)
        old, new = b"{ return p }", b"{ return nil }"
    else:
        return connected.prepare(folder, case, source/"engine")
    assert original.count(old) == 1
    (folder/"replacement").write_bytes(original.replace(old, new))
    return target, original


def sample(run):
    data = {k: run[k] for k in ("peak_bytes", "cpu_ns", "wall_ns", "cache_bytes")}
    for i, stage in enumerate(STAGES):
        r = run[stage]
        rec = {k: v for k, v in r.items() if k not in ("searches", "calls", "omitted_searches")}
        rec.update(publish_ns=run["published_ns"][i], retire_ns=run["retire_ns"][i],
                   arena_drop_ns=run["arena_drop_ns"][i], scan_ns=run["scans"][i][0],
                   scan_digest=str(run["scans"][i][1]))
        data[stage] = rec
    return data


def build_all(root, history=False, modes=MODES, engine_source=None):
    binaries = {}
    base_flags = rows.FLAGS
    try:
        for mode, (revision, resident) in modes.items():
            rows.FLAGS = [*base_flags]
            if mode in ("resident", "previous"):
                rows.FLAGS.append("-define:ODVISER_MEMORY_CONNECTED=true")
            folder = root/mode
            folder.mkdir()
            binaries[mode] = rows.build(folder, revision, resident=resident, identity=True,
                                        history=history, engine_source=engine_source)
    finally:
        rows.FLAGS = base_flags
    return binaries


def structural(before, after):
    return {stage: [*rows.compare_cache(before[stage], after[stage]),
                    *(["ordered_graph_digest"] if before[stage]["scan_digest"] !=
                      after[stage]["scan_digest"] else [])] for stage in STAGES}


def trials(root, binaries, cases, repeat, emit, source=rows.ROOT/"src"):
    issues = False
    for case in cases:
        oracle = None
        identity = None
        for trial in range(repeat):
            # Reverse the whole block on the second pass to balance order.
            order = list(binaries) if trial % 2 else list(reversed(binaries))
            block = {}
            for mode in order:
                with tempfile.TemporaryDirectory(dir=root) as tmp:
                    folder = Path(tmp)
                    target, original = prepare(folder, case, source)
                    before = rows.fingerprint(folder/"source")
                    replacement = (folder/"replacement").read_bytes()
                    target.write_bytes(replacement)
                    after = rows.fingerprint(folder/"source")
                    if identity and identity != (before, after):
                        raise ValueError(f"source drift in {case}")
                    identity = before, after
                    rec = dict(case=case, mode=mode, trial=trial, before=before, after=after)
                    try:
                        rec.update(sample(rows.run(binaries[mode], folder, target, original)))
                    except RuntimeError as exc:
                        if not any(k in str(exc) for k in ("memory_guard", "timeout", "insufficient headroom")):
                            raise
                        rec["guard"] = str(exc)
                        issues = True
                    emit(rec)
                    print(case, trial, mode, rec.get("guard", round(rec.get("edited", {}).get("publish_ns", 0)/1e6)), flush=True)
                    if "guard" not in rec:
                        block[mode] = rec
            control = "clean" if "clean" in binaries else "previous"
            if control in block:
                if oracle and any(structural(oracle, block[control]).values()):
                    issues = True
                    emit(dict(case=case, trial=trial, drift=control+" repeat"))
                oracle = block[control]
            for mode, rec in block.items():
                if oracle:
                    diff = structural(oracle, rec)
                    if any(diff.values()):
                        emit(dict(case=case, trial=trial, mode=mode, structural_difference=diff))
                        issues |= mode in ("ordinary", "resident")
    return issues


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--cases", nargs="+", choices=CASES, default=CASES)
    p.add_argument("--repeat", type=int, default=2)
    p.add_argument("--output", type=Path, required=True)
    p.add_argument("--previous", help="Compare only connected builds before and after a repair")
    p.add_argument("--input-rev", help="Pin the engine and full production source datasets")
    p.add_argument("--build-input", action="store_true", help="Build the three current modes from the pinned dataset revision")
    args = p.parse_args()
    if args.repeat < 2:
        p.error("at least two alternating blocks required")
    rows.BUILD.mkdir(parents=True, exist_ok=True)
    with (rows.BUILD/"runner.lock").open("w+b") as lock, tempfile.TemporaryDirectory(prefix="odviser-readiness-") as d:
        rows.lock_file(lock)
        root = Path(d)
        modes = MODES
        if args.previous:
            modes = {"previous":(args.previous, True), "resident":MODES["resident"]}
        source = input_sources(root, args.input_rev)
        engine_source = source if args.build_input else rows.ROOT/"src"
        bins = build_all(root, modes=modes, engine_source=engine_source)
        with args.output.open("x", encoding="utf8") as out:
            def emit(record):
                print(json.dumps(record, separators=(",", ":")), file=out, flush=True)
            emit(dict(hardware=rows.hardware(), flags=rows.FLAGS, modes=modes, input_rev=args.input_rev,
                      current=rows.output("git","rev-parse","HEAD"), source=rows.fingerprint(engine_source),
                      binaries={k: hashlib.sha256(v.read_bytes()).hexdigest() for k,v in bins.items()}))
            if trials(root, bins, args.cases, args.repeat, emit, source):
                raise SystemExit(2)


if __name__ == "__main__":
    main()
