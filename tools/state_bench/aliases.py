"""Compare local alias chains and branches with controls rooted in local storage."""
import argparse
from pathlib import Path
import tempfile
import time

import pairs
import run


def generate(root, shape, size, aliases):
    if size < 1 or shape not in ("chain", "width"):
        raise ValueError("choose chain or width and a positive size")
    count = 1 if shape == "chain" else size
    params = ", ".join(f"p{i}" for i in range(count))
    lines = ["package alias_bench", "Cell :: struct { value: int }",
             f"probe :: proc({params}: ^Cell, pick: int) {{",
             "    other := &Cell{}", "    _ = other",
             "    q0 := " + ("p0" if aliases else "other")]
    for i in range(1, size):
        if shape == "chain":
            lines.append(f"    q{i} := q{i-1}")
        else:
            src = f"p{i}" if aliases else "other"
            lines.append(f"    if pick == {i} {{ q0 = {src} }}")
    end = size-1 if shape == "chain" else 0
    lines.extend([f"    q{end}.value += 1", "}"])
    with (root / "main.odin").open("x", encoding="utf-8") as output:
        print(*lines, sep="\n", file=output)
    return count


def validate(exe, root, count, aliases):
    _, log = run.invoke(exe, root, root, ["--parameter-timing"])
    row = dict(item.split("=") for item in log.splitlines()[0].split())
    expected = min(count, 16) if aliases else 0
    if (int(row["formals"]) != count or int(row["direct"]) != expected or
            int(row["read_only"]) != (0 if aliases else count) or
            int(row["largest_set"]) != expected or
            bool(int(row["limited_inputs"])) != (aliases and count > 16)):
        raise ValueError(f"Unexpected alias effects for {count} inputs: {row}")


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
    path = build / f"alias-pairs-{time.time_ns()}.jsonl"
    print(path, flush=True)
    with path.open("x", encoding="utf-8") as out:
        pairs.header(out, exes, args, target="host", scope="generated local aliases")
        for shape, sizes in (("chain", (10, 100, 1000, 10000)), ("width", (2, 8, 16, 32, 128))):
            for size in sizes:
                for aliases in (False, True):
                    label = f"{shape}-{size}-" + ("alias" if aliases else "control")
                    with tempfile.TemporaryDirectory() as tmp:
                        args.project = Path(tmp)
                        count = generate(args.project, shape, size, aliases)
                        validate(exes[1], args.project, count, aliases)
                        run.compare(exes, args, [], out, label=label)


if __name__ == "__main__":
    main()
