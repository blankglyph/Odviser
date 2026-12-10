"""Measure positional churn, never timing, in a disposable copy of the engine."""
import argparse
from collections import Counter, defaultdict
import json
from pathlib import Path
import shutil
import subprocess
import tempfile

from incremental import edits
from run import BUILD, ROOT, WINDOWS, fingerprint, lock_file, measure, memory, MIB

DRIVER = """package main
import "core:fmt"
import "core:os"
import e "../src/engine"
main :: proc() {
    c:=e.build_catalog(os.args[1],&e.Config{odin_root=ODIN_ROOT})
    for d in c.diagnostics { assert(d.warning) }
    idx:=e.build_cleanup_index(&c)
    for v in 1..=idx.next {
        window:=e.cleanup_edges(idx.forward,v)
        for arc in window.arcs {
            a:=e.cleanup_bound(window,arc)
            fmt.println("edge",v,a.to,a.call,int(a.kind),a.path,a.evidence)
        }
    }
}
"""


def build_probe(tmp):
    shutil.copytree(ROOT/"src",tmp/"src",ignore=shutil.ignore_patterns(".odviser"))
    code = tmp/"src/engine/cleanup_review.odin"
    text = code.read_text(encoding="utf8")
    start = "        defer memory_progress_advance(progress)"
    end = "        cleanup_statement(&r,e.body)"
    if text.count(start)!=1 or text.count(end)!=1:
        raise ValueError("review the procedure-loop instrumentation")
    text = text.replace(start, start+"\n        first,proof:=idx.next,len(idx.evidence)")
    code.write_text(text.replace(end, end+"""
        fmt.println("body",e.name,i,e.source.offset,first,idx.next,len(idx.evidence)-proof,proof)"""),encoding="utf8")
    (tmp/"driver").mkdir()
    (tmp/"driver/main.odin").write_text(DRIVER,encoding="utf8")
    exe = tmp/("probe.exe" if WINDOWS else "probe")
    subprocess.run(["odin","build","driver","-o:speed","-out:"+str(exe)],cwd=tmp,check=True)
    return exe


def capture(tmp,exe,src):
    result = measure([exe,src],tmp,120,min(4096*MIB,memory()[1]//2),1800*MIB)
    if result["status"]!="ok":
        raise RuntimeError(str(result)+(tmp/"output.log").read_text()[-500:])
    bodies = {}
    rows = defaultdict(list)
    for line in (tmp/"output.log").read_text().splitlines():
        kind, key, *fields = line.split()
        if kind=="body":
            if key in bodies:
                raise ValueError(f"non-unique generated procedure {key}")
            bodies[key] = tuple(map(int,fields))
        elif kind=="edge":
            rows[int(key)].append(tuple(map(int,fields)))
        else:
            raise ValueError(line)
    if not bodies or not rows:
        raise ValueError("empty probe")
    return bodies,rows


def changes(src):
    yield "unchanged", None
    first = src/"part_0000.odin"
    last = sorted(src.glob("part_*.odin"))[-1]
    for position, file in (("first",first),("last_file",last)):
        old = file.read_bytes()
        for label, replacement in (("remove_free",b"    p^ = n       "),
                                   ("add_allocation",b"    defer free(p)\n    q := new(int)\n    free(q)")):
            updated = old.replace(b"    defer free(p)",replacement,1)
            assert old!=updated
            file.write_bytes(updated)
            yield position+"_"+label, "step_"+str(int(file.stem.split("_")[1])*27)
            file.write_bytes(old)
    old = first.read_bytes()
    first.write_bytes(old.replace(b"package corpus\n",b"package corpus\n// moved\n",1))
    yield "move_lines", None
    first.write_bytes(old.replace(b"package corpus\n",b"package corpus\nextra :: proc() {}\n",1))
    yield "insert_procedure", None
    first.write_bytes(old)
    shared = src/"shared.odin"
    shared.write_bytes(shared.read_bytes().replace(b"p: ^int",b"p: ^int, other: ^int"))
    yield "shared_layout", None


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--lines",type=int,default=100000)
    parser.add_argument("--output",type=Path,required=True)
    args = parser.parse_args()
    if not 2000<=args.lines<=100000 or args.lines%1000:
        parser.error("choose 2K to 100K in 1K increments")
    BUILD.mkdir(parents=True,exist_ok=True)
    with (BUILD/"runner.lock").open("w+b") as lock, tempfile.TemporaryDirectory(prefix="odviser-graph-") as temp:
        lock_file(lock)
        tmp = Path(temp)
        exe = build_probe(tmp)
        src = tmp/"source"
        src.mkdir()
        next(edits(src,args.lines))
        base,graph = capture(tmp,exe,src)
        report = dict(engine=fingerprint(ROOT/"src"),source=fingerprint(src),procedures=len(base),
                      nonempty_rows=len(graph),edits={})
        for label,edited in changes(src):
            bodies,rows = capture(tmp,exe,src)
            names = base.keys()-{edited}
            assert names<=bodies.keys()
            def count(slot):
                return sum(base[name][slot]!=bodies[name][slot] for name in names)
            changed = [k for k in graph.keys()|rows.keys() if graph.get(k)!=rows.get(k)]
            diff = dict(unchanged_bodies=len(names),entry_index=count(0),source_offset=count(1),
                        value_start=count(2),value_end=count(3),evidence_count=count(4),evidence_start=count(5),
                        changed_numeric_rows=len(changed),
                        order_only=sum(Counter(graph.get(k,()))==Counter(rows.get(k,())) for k in changed))
            report["edits"][label] = diff
            print(label,diff,flush=True)
        with args.output.open("x") as output:
            json.dump(report,output,indent=2)
            output.write("\n")


if __name__=="__main__":
    main()
