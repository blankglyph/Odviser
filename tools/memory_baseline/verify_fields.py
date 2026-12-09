"""Replay pinned field construction against the same points-to fixpoint in a disposable build."""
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
    driver = root/"tools/fields"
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
    c:=e.build_catalog(e.absolute_path(os.args[1]),&e.Config{odin_root=ODIN_ROOT})
    _=e.build_cleanup_index(&c)
}
""")
    engine = root/"src/engine"
    original = subprocess.check_output(
        ["git","show",revision+":src/engine/cleanup_field_values.odin"],cwd=ROOT,text=True)
    merge = original[original.index("cleanup_field_merge ::"):original.index("cleanup_receiver_operands ::")]
    original = merge + original[original.index("cleanup_field_receiver ::"):original.index("cleanup_field_origins ::")]
    for name in ("cleanup_field_receiver","cleanup_link_field","cleanup_field_procedure",
                 "cleanup_field_merge","memory_add_evidence","cleanup_link"):
        original = original.replace(name+"(", "reference_"+name+"(").replace(name+" ::", "reference_"+name+" ::")
    check = (HERE/"verify_fields.odin.in").read_text()
    maps = ("order_field_inputs","order_exit_guards","order_guards","receiver_edges",
            "uncertain_receiver","field_origin")
    check = replace_once(check, "// RESET_MAPS", "\n".join(f"expected.{m}=nil" for m in maps))
    check = replace_once(check, "// EXPECTED_SIZES", "\n".join(
        f"size_{m}:=len(actual.{m}); for k in expected.{m} "
        f"{{ if k not_in actual.{m} {{ size_{m}+=1 }} }}" for m in (*maps,"other_exit_guards")))
    check = replace_once(check, "// CHECK_MAPS", "\n".join(
        f"assert(len(actual.{m})==size_{m})" for m in (*maps,"other_exit_guards"))+"\n"+"\n".join(
        f"for k,v in expected.{m} {{ assert(k in actual.{m} && actual.{m}[k]==v) }}" for m in maps))
    (engine/"check_fields.odin").write_text(check+"\n"+original)
    path = engine/"cleanup_field_values.odin"
    source = replace_once(path.read_text(), "    for key in ordered {","""
    shadow:=b^
    shadow.returned_members=make(map[[2]int]int,b.scratch)
    for k,v in b.returned_members { shadow.returned_members[k]=v }
    reference:=pass
    reference.builder=&shadow
    reference.control_cursors=check_controls(b)
    reference.versions=make([]int,len(versions),b.scratch)
    for key in ordered {""")
    source = replace_once(source, "        cleanup_link_field(&pass,field,temp)", """
        check_one_field(&pass,&reference,field,temp)
    }
    assert(len(shadow.returned_members)==len(b.returned_members))
    for k,v in shadow.returned_members {
        assert(k in b.returned_members && b.returned_members[k]==v)""")
    path.write_text(source)
    path = engine/"cleanup_review.odin"
    source = path.read_text()
    marker = "cleanup_link :: proc("
    start = source.index("{",source.index(marker))+1
    source = source[:start]+"""
    if check_active && from!=0 && to!=0 && from!=to {
        assert(check_cursor<len(check_links))
        want:=check_links[check_cursor]; check_cursor+=1
        assert(from==want.from && want.edge==Cleanup_Edge{to,call,path,kind,evidence})
    }
""" + source[start:]
    source = replace_once(source,"    cleanup_link_field_values(b,storage,pts)","""
    cleanup_link_field_values(b,storage,pts)
    fmt.println("VERIFIED_FIELDS",idx.next,check_total,len(idx.evidence),len(idx.field_origin),len(idx.receiver_edges),idx.points_limited)""")
    # Independently replay the original map membership test, including
    # insertions from indirect calls and newly linked edges.
    source = replace_once(source,"    if node==0 || !cleanup_state_insert(has,node,fact) { return }","""
    if node==0 { return }
    seen:=check_seen[{node,fact}]
    inserted:=cleanup_state_insert(has,node,fact)
    assert(inserted!=seen)
    if seen { return }
    check_seen[{node,fact}]=true""")
    source = replace_once(source, "    has:Cleanup_State_Set", """
    check_seen=make(map[[2]int]bool,heap)
    defer delete(check_seen)
    has:Cleanup_State_Set""")
    path.write_text(source+"\ncheck_seen:map[[2]int]bool\n")
    return driver


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("project", type=Path, nargs="+")
    args = parser.parse_args()
    revision = (HERE/"equivalence/reference.txt").read_text().strip()
    with tempfile.TemporaryDirectory(prefix="odviser-field-check-") as folder:
        root = Path(folder)
        driver = stage(root,revision)
        exe = root/("check.exe" if sys.platform=="win32" else "check")
        subprocess.run(["odin","build",driver,"-o:speed","-define:ODVISER_MEMORY_BENCH=true",
                        "-out:"+str(exe)],cwd=root,check=True)
        for i,source in enumerate(args.project):
            work = root/str(i)
            project = work/"source"
            project.mkdir(parents=True)
            snapshot(source.resolve(strict=True),project)
            stats = measure([exe,project],work,650,8200*MIB,2400*MIB)
            lines = (work/"output.log").read_text(errors="replace").splitlines()
            checked = [s for s in lines if s.startswith("VERIFIED_FIELDS ")]
            if stats["status"]!="ok" or len(checked)!=1:
                raise SystemExit(str(stats)+"\n"+"\n".join(lines)[-1800:])
            _,values,edges,evidence,origins,receivers,limited = checked[0].split()
            if not int(origins) or not int(edges):
                raise SystemExit("expected a workload with field origins and edges")
            print(json.dumps(dict(reference=revision,dataset=fingerprint(project),values=int(values),
                                  link_calls=int(edges),evidence=int(evidence),origins=int(origins),
                                  receivers=int(receivers),points_limited=limited=="true")),flush=True)


if __name__ == "__main__":
    main()
