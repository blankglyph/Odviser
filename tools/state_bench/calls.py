"""Compare propagation on deep chains and many callers of one shared leaf."""
import argparse
from pathlib import Path
import tempfile
import time

import effects
import pairs
import run


def graph_report(log):
    """Return each generated procedure's label, call distance and resolved destinations."""
    entries = {}
    for line in log.splitlines()[1:]:
        if not line.startswith("  "):
            _, formal, _, label = line.split()
            name = formal.removeprefix("state_graph.").removesuffix("[0]")
            if name in entries:
                raise ValueError(f"Duplicate summary for {name}")
            entries[name] = entry = dict(label=label, hops=0 if label == "Direct" else None, calls=[])
        elif line.startswith("  indirect_hops="):
            entry["hops"] = int(line.split("=")[1])
        elif " via_alias call=" in line:
            entry["calls"].append(line.split(" call=state_graph.")[1].split("[")[0])
    return entries


def validate(exe, source, work, expected):
    _, log = run.invoke(exe, source, work, ["--parameters"])
    actual = graph_report(log)
    if actual.keys() != expected.keys():
        raise ValueError("Missing or extra procedure in generated graph")
    for name, entry in actual.items():
        spec = expected[name]
        if (entry["label"], entry["hops"], sorted(entry["calls"])) != (
                spec["label"], spec["hops"], sorted(spec["calls"])):
            raise ValueError(f"Wrong result at {name}: {entry} vs {spec}")
    # Expand just one longest witness. Following every chain from every
    # wrapper would measure quadratic output volume instead of solving.
    start = max(expected, key=lambda name: expected[name]["hops"] or 0)
    distance = expected[start]["hops"]
    if distance:
        _, trace = run.invoke(exe, source, work, [f"--parameter-trace:state_graph.{start}[0]"])
        lines = trace.splitlines()
        if lines[1] != f"Indirect hops={distance} path=.health" or len(lines) != distance+3:
            raise ValueError(f"Wrong explanation for {start}: {lines[:2]}")
        current = start
        for line in lines[2:-1]:
            _, formal, op, via, *_ = line.split()
            name = formal.removeprefix("state_graph.").removesuffix("[0]")
            if name != current or op != "Call" or via != "via_alias":
                raise ValueError(f"Wrong predecessor for {current}: {line}")
            current = min(expected[name]["calls"], key=lambda child: expected[child]["hops"])
        if current != "leaf" or not lines[-1].endswith("state_graph.leaf[0] Read_Write"):
            raise ValueError("Witness failed to reach the leaf store")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--repeat", type=int, default=10)
    pairs.arguments(parser)
    args = parser.parse_args()
    exes = pairs.binaries(parser, args)
    if not exes or args.repeat < 1:
        parser.error("supply two executables, revisions and a positive repeat count")
    args.queries = args.coverage = False
    args.parameters = True
    build = run.ROOT / "build/state-bench"
    build.mkdir(parents=True, exist_ok=True)
    path = build / f"call-pairs-{time.time_ns()}.jsonl"
    print(path, flush=True)
    with path.open("x", encoding="utf-8") as out:
        pairs.header(out, exes, args, target="host", scope="generated calls", seed=42)
        for shape in ("chain", "fanout"):
            for size in (100, 1000, 10000):
                for writes in (False, True):
                    label = f"{shape}-{size}-" + ("write" if writes else "read")
                    with tempfile.TemporaryDirectory() as tmp:
                        args.project = Path(tmp) / "source"
                        expected = effects.generate_effects(args.project, shape, size, writes, seed=42)
                        validate(exes[1], args.project, Path(tmp), expected)
                        run.compare(exes, args, [], out, label=label)


if __name__ == "__main__":
    main()
