"""Separate allocation census. Only instrument a private benchmark copy."""
import argparse
import json
from pathlib import Path
import subprocess
import tempfile

import generations
import rows


def instrument(folder):
    def patch(name, *changes):
        path = folder/("tools/rows/main.odin" if name == "main" else f"src/engine/{name}.odin")
        source = path.read_text(encoding="utf8")
        for old, new in changes:
            if source.count(old) != 1:
                raise ValueError((name, old, source.count(old)))
            source = source.replace(old, new)
        path.write_text(source, encoding="utf8")

    (folder/"src/engine/generation_census.odin").write_text("""package engine
import "core:fmt"
import "core:sync"

@(thread_local) census_max:i64
census_lock:sync.Mutex
census :: proc(label:string,values:..int) {
    sync.mutex_lock(&census_lock)
    defer sync.mutex_unlock(&census_lock)
    fmt.print("CENSUS ",label)
    for n in values { fmt.print(" ",n) }
    fmt.println()
}
""", encoding="utf8")
    init = "mem.dynamic_arena_init(&scratch,runtime.heap_allocator(),runtime.heap_allocator())"
    tracked = """trace:Bench_Backing
    alloc:=bench_backing(&trace)
    defer bench_release(&trace)
    mem.dynamic_arena_init(&scratch,alloc,alloc)"""
    report = "defer { census_max=max(census_max,bench_region(&trace).peak) }"
    patch("cleanup_findings",
          (init+"\n    defer mem.dynamic_arena_destroy(&scratch)\n    context.allocator=mem.dynamic_arena_allocator(&scratch)\n    if q:=options.origins;",
           tracked+"\n    "+report+"\n    defer mem.dynamic_arena_destroy(&scratch)\n    context.allocator=mem.dynamic_arena_allocator(&scratch)\n    if q:=options.origins;"),
          ("work=make([dynamic][2]int,runtime.heap_allocator())", "work=make([dynamic][2]int,alloc)"),
          ("cleanup_state_set_init(&f.seen,runtime.heap_allocator())", "cleanup_state_set_init(&f.seen,alloc)"))
    patch("memory_parallel_searches",
          ("    defer delete(queue)\n    for {", """    defer delete(queue)
    census_max=0
    defer { census("search",int(job.tasks[0].query),len(w.first_state)*size_of(int),cap(queue)*size_of([2]i32),int(census_max)) }
    for {"""))
    patch("memory_order", (init, tracked+'\n    defer { census("order",int(bench_region(&trace).peak)) }'))
    patch("memory_evidence",
          ("if reuse.procedure==nil { "+init+" }", """trace:Bench_Backing
    if reuse.procedure==nil {
        alloc:=bench_backing(&trace)
        mem.dynamic_arena_init(&scratch,alloc,alloc)
    }
    defer if reuse.procedure==nil {
        census_max=max(census_max,bench_region(&trace).peak)
        bench_release(&trace)
    }"""),
          ("    run :: proc(b:^Batch) {", """    run :: proc(b:^Batch) {
        census_max=0
        defer { census("lifetime",int(census_max)) }"""))
    patch("cleanup_review",
          (init, tracked),
          ("    memory_rows_owner(&idx,.Linker)", """    census("linker",len(b.out_calls)*size_of([3]int),len(idx.fields)*size_of(Cleanup_Field),
           len(idx.indirect),len(b.call_operands),int(bench_region(&trace).peak))
    memory_rows_owner(&idx,.Linker)"""),
          ("    if idx.row_build!=nil { memory_rows_freeze(&idx) }", """    census("pre_freeze",bench_resident(),int(bench_region(&trace).peak))
    if idx.row_build!=nil { memory_rows_freeze(&idx) }
    census("post_freeze",bench_resident())"""))
    patch("main",
          ("    mem.dynamic_arena_init(&arena)", """    backing:e.Bench_Backing
    a:=e.bench_backing(&backing)
    defer e.bench_release(&backing)
    mem.dynamic_arena_init(&arena,a,a)
    e.census("start",e.bench_resident())"""),
          ("    overview=e.memory_overview", """    e.census("index",e.bench_resident(),int(e.bench_region(&backing).live),len(idx.names),len(idx.objects))
    overview=e.memory_overview"""),
          ("    release:=e.bench_now()", """    e.census("before_drop",e.bench_resident(),int(e.bench_region(&backing).live))
    release:=e.bench_now()"""),
          ("    published:=e.bench_now()", """    published:=e.bench_now()
    e.census("after_drop",e.bench_resident())"""))


def stage(root, check=False):
    exe = rows.build(root, None, identity=True, check=True)
    instrument(root)
    cmd = ["odin", "check", "tools/rows", *rows.FLAGS[1:]] if check else [
        "odin", "build", "tools/rows", *rows.FLAGS, "-out:"+str(exe)]
    subprocess.run(cmd, cwd=root, check=True)
    return exe


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--case", choices=["engine", "100000", "ui", "optics"], default="engine")
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    rows.BUILD.mkdir(exist_ok=True, parents=True)
    with (rows.BUILD/"runner.lock").open("w+b") as lock, tempfile.TemporaryDirectory() as tmp:
        rows.lock_file(lock)
        root = Path(tmp)
        exe = stage(root)
        historical = root/"before"
        historical.mkdir()
        rows.build(historical, generations.REVISIONS["18B.4"], identity=True, check=True)
        measure(root, historical, exe, args.case, args.output)


def measure(root, historical, exe, case, output):
    d = root/"trial"
    d.mkdir()
    inputs = generations.prepare(d, case, historical/"src/engine")
    before = rows.fingerprint(d/"source")
    r = rows.run(exe, d, *inputs)
    phases = []
    for line in (d/"output.log").read_text(errors="replace").splitlines():
        if line.startswith("CENSUS "):
            _, key, *values = line.split()
            if key == "start":
                phases.append({})
            phases[-1].setdefault(key, []).append(list(map(int, values)))
    assert len(phases) == 2 and all("after_drop" in phase for phase in phases)
    with output.open("x") as f:
        json.dump(dict(case=case, before=before, phases=phases,
                       run=generations.sample(r)), f, separators=(",", ":"))


if __name__ == "__main__":
    main()
