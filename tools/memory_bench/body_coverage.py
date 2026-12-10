"""Classify actual procedure walks in an isolated release index, stopping before linking."""
import argparse
from collections import defaultdict
import json
from pathlib import Path
import subprocess
import tempfile

from datasets import SHAPES, SIZES, fingerprint, generate, snapshot
from run import ROOT, BUILD, FLAGS, WINDOWS, hardware, lock_file, measure, memory, MIB

REAL = {"engine": ROOT/"src/engine", "ui":ROOT/"src/ui", "odviser":ROOT/"src",
        "codec":ROOT/"../../Argenty/cache_codec","optics":ROOT/"../../OdinOptics/optics"}

CODE = """
        entry_guard:=r.guard
        entry_start:=bench_now()
        before_body:=memory_leaf_mark(&idx,&b)
        before_leaves:=len(idx.increment.current.leaves)
        before_indirect,before_async:=len(idx.indirect),len(idx.async_events)
        defer {
            elapsed:=bench_now()-entry_start
            reason:="shape"
            if len(idx.increment.current.leaves)>before_leaves { reason="leaf" }
            else if e.nested_literal { reason="nested" }
            else if e.conditional || entry_guard!=GUARD_TRUE { reason="conditional" }
            else if !e.callable { reason="not_callable" }
            else if len(e.params)>1 { reason="many_params" }
            else if len(e.results)>1 { reason="many_results" }
            else if len(e.results)==1 && !body_unnamed_result(e.results[0].name) { reason="named_result" }
            else if !coverage_eligible(r,&e,entry_guard) { reason="binding" }
            else if len(e.params)==1 && e.params[0].type_name!="int" && e.params[0].type_name!="^int" { reason="parameter_type" }
            else if len(e.results)==1 && e.results[0].type_name!="int" && e.results[0].type_name!="^int" { reason="result_type" }
            else if memory_leaf_shape(&e) { reason="capture_or_space" }
            tags:=make(map[string]bool)
            after:=memory_leaf_mark(&idx,&b)
            if after.calls>before_body.calls { tags["calls"]=true }
            if after.fields>before_body.fields { tags["fields"]=true }
            if after.borrows>before_body.borrows { tags["borrow"]=true }
            if after.allocations>before_body.allocations { tags["allocation"]=true }
            if after.releases>before_body.releases { tags["release"]=true }
            if len(idx.indirect)>before_indirect { tags["indirect"]=true }
            if len(idx.async_events)>before_async { tags["async"]=true }
            if len(e.params)>1 { tags["multi_param"]=true }
            if len(e.results)>1 { tags["multi_result"]=true }
            for res in e.results { if !body_unnamed_result(res.name) { tags["named"]=true } }
            visitor:=ast.Visitor{data=&tags,visit=proc(v:^ast.Visitor,node:^ast.Node)->^ast.Visitor {
                if node==nil { return nil }
                a:=(^map[string]bool)(v.data)
                #partial switch _ in node.derived {
                case ^ast.Proc_Lit: a^["nested"]=true; return nil
                case ^ast.For_Stmt,^ast.Range_Stmt: a^["loop"]=true
                case ^ast.If_Stmt,^ast.When_Stmt,^ast.Switch_Stmt: a^["branch"]=true
                case ^ast.Defer_Stmt: a^["defer"]=true
                case ^ast.Map_Type,^ast.Dynamic_Array_Type,^ast.Index_Expr: a^["collection"]=true
                case ^ast.Assign_Stmt,^ast.Value_Decl: a^["locals"]=true
                case ^ast.Call_Expr: a^["invocation"]=true
                }
                return v
            }}
            ast.walk(&visitor,e.body)
            fmt.print("BODY", " ",i," ",elapsed," ",reason)
            for name in tags { fmt.print(" ",name) }
            fmt.println()
        }
"""

DRIVER = """package main
import "core:mem"
import "core:os"
import e "../src/engine"
main :: proc() {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    e.bench_start()
    c:=e.build_catalog(os.args[1],&e.Config{odin_root=ODIN_ROOT})
    inc:e.Memory_Increment
    mem.dynamic_arena_init(&inc.arena)
    inc.active=true
    defer e.memory_finish_increment(&inc)
    _=e.build_cleanup_index(&c,increment=&inc)
}
"""


SHADOW = """
    fmt.println("CUT",len(inc.current.group.output),e.bench_counts[.group_candidates])
    if len(inc.current.group.output)==0 { return }
    fresh:=e.build_catalog(os.args[1],&e.Config{odin_root=ODIN_ROOT})
    shadow:e.Memory_Increment
    mem.dynamic_arena_init(&shadow.arena)
    shadow.active=true
    shadow.prior_group=inc.current.group
    defer e.memory_finish_increment(&shadow)
    _=e.build_cleanup_index(&fresh,increment=&shadow)
    fmt.println("CHECKED",shadow.group_checked)
"""


def build(folder,verify=False):
    src=folder/"src/engine"
    snapshot(ROOT/"src/engine",src)
    p=src/"cleanup_review.odin"
    s=p.read_text(encoding="utf8")
    a="        if idx.increment!=nil && !measure_selectors && memory_leaf_body("
    b="    bench_lap(.procedures,&phase_clock)"
    assert s.count(a)==s.count(b)==1
    code=CODE
    if (src/"memory_group.odin").exists():
        code=code.replace('else if len(e.params)>1 { reason="many_params" }',
                          'else if len(e.params)>LEAF_PARAM { reason="formal_capacity" }')
        code=code.replace('else if !coverage_eligible', '''else if coverage_complex_parameter(&e) { reason="parameter_type" }
            else if !coverage_eligible''')
        code=code.replace('            after:=memory_leaf_mark', '''            if len(idx.increment.current.leaves)==before_leaves && reason=="capture_or_space" &&
               idx.increment.leaf_bytes>=LEAF_SPACE { reason="space" }
            for field in idx.fields[before_body.fields:] {
                if field.write { tags["field_write"]=true } else { tags["field_read"]=true }
            }
            for p in e.params {
                if strings.has_prefix(p.type_name,"^") { tags["pointer_parameter"]=true }
                if strings.contains(p.type_name,"Allocator") { tags["allocator_parameter_spelling"]=true }
            }
            if strings.contains(e.signature,"$") { tags["generic_signature"]=true }
            if e.conditional { tags["conditional_declaration"]=true }
            if e.nested_literal { tags["literal_body"]=true }
            if len(idx.context_events)>before_body.contexts { tags["allocator_event"]=true }
            if len(idx.stores)>before_body.stores { tags["store"]=true }
            if len(b.channel_sites)>before_channels { tags["channel"]=true }
            if len(b.selected_groups)>before_selected { tags["overload"]=true }
            after:=memory_leaf_mark''')
        code=code.replace("        entry_guard:=", "        before_channels,before_selected:=len(b.channel_sites),len(b.selected_groups)\n        entry_guard:=")
    p.write_text(s.replace(a,code+a).replace(b,b+"\n    if bench_now()>0 { return idx }"),encoding="utf8")
    (src/"coverage.odin").write_text("""package engine
coverage_complex_parameter :: proc(e:^Catalog_Entry)->bool {
    for p in e.params { if p.type_name!="int" && p.type_name!="^int" { return true } }
    return false
}
coverage_eligible :: proc(reader:Cleanup_Reader,e:^Catalog_Entry,guard:Cleanup_Predicate)->bool {
    r:=reader; r.guard=guard
    return memory_leaf_eligible(&r,e)
}
""",encoding="utf8")
    (folder/"driver").mkdir()
    driver=DRIVER
    flags=list(FLAGS)
    if verify:
        flags.append("-define:ODVISER_VERIFY_GROUPS=true")
        driver=driver.replace('import "core:os"', 'import "core:os"\nimport "core:fmt"')
        driver=driver.rstrip()[:-1]+SHADOW+"}\n"
    (folder/"driver/main.odin").write_text(driver,encoding="utf8")
    exe=folder/("coverage.exe" if WINDOWS else "coverage")
    subprocess.run(["odin","build","driver",*flags,"-out:"+str(exe)],cwd=folder,check=True)
    return exe


def profile(lines):
    groups=defaultdict(lambda:[0,0])
    cut=next((x.split() for x in lines if x.startswith("CUT ")),None)
    if cut and int(cut[1]) and not any(x.startswith("CHECKED ") for x in lines):
        raise RuntimeError("missing shadow result")
    checked=next((int(x.split()[1]) for x in lines if x.startswith("CHECKED ")),0)
    for line in lines:
        if line.startswith("CUT "):
            break
        if not line.startswith("BODY"):
            continue
        _,entry,ns,reason,*tags=line.split()
        if checked:
            tags.extend("verified/"+tag for tag in list(tags))
            tags.append("verified_group")
            checked-=1
        elif reason!="leaf" and cut:
            tags.extend("outside/"+tag for tag in list(tags))
            tags.append("outside")
        for tag in ["all","reject/"+reason if reason!="leaf" else "leaf",*tags]:
            groups[tag][0]+=1
            groups[tag][1]+=int(ns)
    if not groups or checked:
        raise RuntimeError(lines[-3:])
    return dict(sorted(groups.items()))


def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--verify",action="store_true",help="Measure the capture walk and compare the group to a second independent walk")
    parser.add_argument("--cases",nargs="+",choices=[*REAL,*SHAPES,*map(str,SIZES)])
    parser.add_argument("--output",type=Path,required=True)
    parser.add_argument("--repeat",type=int,default=2)
    args=parser.parse_args()
    if args.repeat<1:
        parser.error("positive repeat required")
    BUILD.mkdir(exist_ok=True,parents=True)
    failures=[]
    with (BUILD/"runner.lock").open("w+b") as lock, tempfile.TemporaryDirectory() as tmp:
        lock_file(lock)
        root=Path(tmp)
        exe=build(root,args.verify)
        with args.output.open("x") as out:
            print(json.dumps(dict(hardware=hardware(),engine=fingerprint(ROOT/"src/engine"),flags=FLAGS,verify=args.verify)),file=out)
            for key in args.cases or [*REAL,*SHAPES,*map(str,SIZES)]:
                src=root/key
                src.mkdir()
                if key in REAL:
                    if not REAL[key].is_dir():
                        print("unavailable",key)
                        continue
                    snapshot(REAL[key],src)
                else:
                    generate(src,"scale" if key.isdigit() else key,int(key) if key.isdigit() else 2000)
                dataset=fingerprint(src)
                for i in range(args.repeat):
                    r=measure([exe,src],root,150,min(5500*MIB,int(memory()[1]*0.7)),1600*MIB)
                    lines=(root/"output.log").read_text(errors="replace").splitlines()
                    data=profile(lines) if r["status"]=="ok" else {}
                    print(json.dumps(dict(case=key,run=i,dataset=dataset,groups=data,observation=r)),file=out,flush=True)
                    print(key,i,r["status"],data.get("all"),data.get("leaf"),flush=True)
                    if not data:
                        failures.append((key,i,r["status"]))
                        print(str(lines[-2:])[-300:])
                        break
    if failures:
        raise SystemExit(f"Incomplete coverage runs: {failures}")


if __name__=="__main__":
    main()
