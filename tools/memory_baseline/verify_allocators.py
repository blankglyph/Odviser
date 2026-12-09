"""Compare ordered allocator walks with the corrected solver in a disposable engine."""
from pathlib import Path
import argparse
import json
import shutil
import subprocess
import sys
import tempfile

from verify_outcomes import HERE, ROOT, replace_once, measure, MIB, snapshot, fingerprint


def stage(root, revision):
    shutil.copytree(ROOT/"src", root/"src")
    driver = root/"tools/allocators"
    driver.mkdir(parents=True)
    (driver/"main.odin").write_text("""
package main
import "core:os"
import "core:mem"
import e "../../src/engine"

main :: proc() {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    e.bench_start()
    if os.args[1]=="--boundary" { e.verify_flow_boundary(); return }
    c:=e.build_catalog(e.absolute_path(os.args[1]),&e.Config{odin_root=ODIN_ROOT})
    idx:=e.build_cleanup_index(&c)
    _=e.memory_overview(&idx,&c)
}
""")
    engine = root/"src/engine"
    original = subprocess.check_output(
        ["git","show",revision+":src/engine/cleanup_findings.odin"],cwd=ROOT,text=True)
    original = original[original.index("cleanup_propagate ::"):original.index("// Intersect the allocation's lifetime")]
    for name in ("cleanup_propagate","cleanup_call_allowed","cleanup_collect_origins",
                 "cleanup_origin_parents","cleanup_flow"):
        original = original.replace(name+"(", "reference_"+name+"(").replace(name+" ::", "reference_"+name+" ::")
    path = engine/"cleanup_findings.odin"
    source = replace_once(path.read_text(), "cleanup_flow ::", "candidate_flow ::")
    source = replace_once(source, "limited:bool, first_state:[]int }",
                          "limited:bool, first_state:[]int, record:bool, queue:[dynamic][2]int }")
    def save_queue(text):
        return replace_once(text,"delete(f.work)", "if s.record { s.queue=f.work } else { delete(f.work) }")
    path.write_text(save_queue(source)+"\n"+save_queue(original)+"\n"+(HERE/"verify_allocators.odin.in").read_text())
    path = engine/"memory_overview.odin"
    path.write_text(replace_once(path.read_text(), "    bench_lap(.owner_setup,&phase_clock)", """
    fmt.println("VERIFIED_SEARCHES",verified_searches,verified_plans,verified_limits,s.limited)
    if verified_searches>0 { return o }
    bench_lap(.owner_setup,&phase_clock)"""))
    return driver


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("project", type=Path, nargs="+")
    args = parser.parse_args()
    revision = (HERE/"equivalence/reference.txt").read_text().strip()
    with tempfile.TemporaryDirectory(prefix="odviser-allocator-check-") as folder:
        root = Path(folder)
        driver = stage(root,revision)
        exe = root/("check.exe" if sys.platform=="win32" else "check")
        subprocess.run(["odin","build",driver,"-o:speed","-define:ODVISER_MEMORY_BENCH=true",
                        "-define:ODVISER_VERIFY_ALLOCATOR_PLAN=true","-out:"+str(exe)],cwd=root,check=True)
        stats = measure([exe,"--boundary"],root,180,1800*MIB,2400*MIB)
        if stats["status"]!="ok":
            raise SystemExit(str(stats)+"\n"+(root/"output.log").read_text(errors="replace")[-1500:])
        print(json.dumps(dict(reference=revision,queue_sizes=[7999999,8000000,8000001],
                              limited=[False,False,True])),flush=True)
        for i,source in enumerate(args.project):
            work = root/str(i)
            project = work/"source"
            project.mkdir(parents=True)
            snapshot(source.resolve(strict=True),project)
            stats = measure([exe,project],work,650,8200*MIB,2400*MIB)
            lines = (work/"output.log").read_text(errors="replace").splitlines()
            checked = [s for s in lines if s.startswith("VERIFIED_SEARCHES ")]
            if stats["status"]!="ok" or len(checked)!=1:
                raise SystemExit(str(stats)+"\n"+"\n".join(lines)[-1800:])
            _,total,plans,limited,partial = checked[0].split()
            if not int(plans):
                raise SystemExit("expected compact allocator searches")
            print(json.dumps(dict(reference=revision,dataset=fingerprint(project),queries=int(total),
                                  planned=int(plans),limited=int(limited),partial=partial=="true")),flush=True)


if __name__ == "__main__":
    main()
