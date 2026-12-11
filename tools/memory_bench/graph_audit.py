"""Paired Phase 18B.7 release benchmarks, with connected reuse on both sides."""
import argparse
from pathlib import Path
import tempfile

import connected
import rows


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base", default="90d82b3")
    parser.add_argument("--cases", nargs="+", choices=connected.CASES,
                        default=("connected","fan","ui-late","optics-late"))
    parser.add_argument("--repeat", type=int, default=2)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    if args.repeat < 1:
        parser.error("at least one pair required")
    connected.BASE = args.base
    rows.FLAGS = [*rows.FLAGS, "-define:ODVISER_MEMORY_CONNECTED=true"]
    rows.BUILD.mkdir(parents=True,exist_ok=True)
    with (rows.BUILD/"runner.lock").open("w+b") as lock, tempfile.TemporaryDirectory() as d:
        rows.lock_file(lock)
        root = Path(d)
        bins = {}
        for name, rev in (("base",args.base),("connected",None)):
            folder = root/name
            folder.mkdir()
            bins[name] = rows.build(folder,rev,identity=True)
        with args.output.open("x") as out:
            connected.trials(root,bins,args.cases,args.repeat,out)


if __name__ == "__main__":
    main()
