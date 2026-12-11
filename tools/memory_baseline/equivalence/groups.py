"""Force a suffix mutation after real fixture bodies, then compare full app observations."""
import argparse
from collections import Counter
import os
from pathlib import Path
import re
import tempfile
import time

from edits import rolling_capture
from graph import compare_graph
from build import ROOT, build
from run_suite import NESTED, checked, compare_run, corpus, encode, observe, save


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--verify", action="store_true", help="Walk independently and check intermediate records")
    parser.add_argument("--connected", action="store_true", help="Retain only the row image between fixture edits")
    parser.add_argument("--graph", action="store_true", help="Also check ordered bound graphs and fact tables")
    parser.add_argument("--case", action="append")
    args = parser.parse_args()
    mode = "VERIFY" if args.verify else "MEMORY"
    out = ROOT/"build/memory-equivalence"/f"groups-{mode}-{time.time_ns()}"
    out.mkdir(parents=True)
    print(out, flush=True)
    counts = Counter()
    with tempfile.TemporaryDirectory(prefix="odviser-group-") as folder, (out/"results.jsonl").open("x") as log:
        tmp = Path(folder)
        fixtures = corpus(tmp)
        for flag in ("ODVISER_VERIFY_GROUPS", "ODVISER_MEMORY_GROUPS", "ODVISER_VERIFY_CONNECTED", "ODVISER_MEMORY_CONNECTED"):
            os.environ.pop(flag, None)
        ordinary = build(ROOT, tmp/"clean", graph=args.graph)
        feature = "CONNECTED" if args.connected else "GROUPS"
        os.environ[f"ODVISER_{mode}_{feature}"] = "1"
        candidate = build(ROOT, tmp/"candidate", graph=args.graph)
        odin = Path(checked(["odin", "root"]).decode().strip())
        roots = [(str(odin), "$ODIN"), (str(tmp), "$CORPUS")]
        roots += [(s.replace("\\", "/"), t) for s,t in roots]
        cases = {p.name for p in fixtures.iterdir() if p.is_dir() and
                 p.name.startswith(("allocator_", "cleanup_", "memory_"))}
        if args.case and set(args.case)-cases:
            parser.error("unknown fixture")
        for name in sorted(args.case or cases):
            src = fixtures/name
            if name in NESTED:
                src = src/"project"
            # Keep every original declaration. Add enough cheap, disconnected
            # procedures that the leading half includes the real fixture.
            data = b"\n".join(p.read_bytes() for p in sorted(src.glob("*.odin")))
            package = re.search(rb"(?m)^\s*package\s+(\w+)",data)
            if not package:
                raise ValueError(name)
            n = max(2, data.count(b"proc")+1)
            tail = src/"zzzz_group_suffix.odin"
            assert not tail.exists()
            prefix = b"package "+package[1]+b"\n"+b"".join(
                f"odviser_suffix_{i} :: proc() {{}}\n".encode() for i in range(n))
            tail.write_bytes(prefix+b"odviser_mutation :: proc() -> int { return 41 }\n")
            work = tmp/(name+"-rolling")
            view = {"memory_scope":"scopes", "memory_evidence":"budget"}.get(name, "normal")
            try:
                changed = prefix+b"odviser_mutation :: proc() -> int { return 42 }\n"
                if args.connected:
                    work.mkdir()
                    with rolling_capture(candidate,src,work,roots,view) as request:
                        request(2,13)
                        tail.write_bytes(changed)
                        actual,meta = request(4,31)
                else:
                    observe(candidate,src,work,"fresh",2,13,view,False,roots,90)
                    tail.write_bytes(changed)
                    actual,meta = observe(candidate,src,work,"incremental",4,31,view,False,roots,90)
                ref,_ = observe(ordinary,src,tmp/(name+"-ref"),"clean",1,0,view,False,roots,90)
                row = compare_run(out,name,ref,actual,meta)
                if args.graph:
                    row["graph_bytes"] = compare_graph(tmp/(name+"-ref"), work, name)
                hits = meta["group_checked" if args.verify else "group_hits"]
                counts["procedures"] += hits
                counts["fallback"] += int(hits==0)
                counts[row["status"]] += 1
                print(name,row["status"],hits,flush=True)
                print(encode(row),file=log,flush=True)
                if row["status"]=="DIFFERENT":
                    save(out/(name+"-clean.json.gz"),ref)
            finally:
                tail.unlink()
    print(dict(counts))
    if counts["DIFFERENT"] or counts["fallback"] or not counts["procedures"]:
        raise SystemExit(1)


if __name__=="__main__":
    main()
