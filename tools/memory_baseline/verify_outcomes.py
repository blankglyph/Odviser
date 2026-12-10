"""Check indexed trace and name queries against pinned functions in a disposable engine build."""
from pathlib import Path
import argparse
import json
import shutil
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.path.insert(0, str(HERE.parent / "memory_bench"))
from datasets import fingerprint, snapshot
from monitor import measure, MIB


def replace_once(text, key, value):
    if text.count(key) != 1:
        raise ValueError("review outcome verification hook: " + key)
    return text.replace(key, value)


def stage(temp, revision):
    shutil.copytree(ROOT/"src", temp/"src")
    shutil.copytree(ROOT/"tests/fixtures/memory_runtime", temp/"tests/fixtures/memory_runtime")
    driver = temp/"tools/memory_bench"
    driver.mkdir(parents=True)
    shutil.copyfile(HERE.parent/"memory_bench/main.odin", driver/"main.odin")
    engine = temp/"src/engine"
    path = engine/"memory_fates.odin"
    original = subprocess.check_output(
        ["git", "show", revision+":src/engine/memory_fates.odin"], cwd=ROOT, text=True)
    reference = original[original.index("memory_frames_at_call ::"):original.index("memory_outcome_site ::")]
    for name in ("memory_frames_at_call", "memory_trace_outcomes", "memory_terminal_fate", "memory_name_results"):
        reference = reference.replace(name, "reference_"+name)
    source = path.read_text()
    start = source.index("memory_trace_outcomes ::")
    signature = source[start:source.index("-> []Memory_Outcome {", start)+len("-> []Memory_Outcome {")]
    source = replace_once(source, signature, "optimized_"+signature)
    source += "\n" + reference + "\n" + signature + """
    // A second trace must not consume a witness budget or change the
    // condition table. The normal engine's bound queries are tested separately.
    assert(s.index.conditions.work==nil)
    actual:=Cleanup_Search{index=s.index,first_state=s.first_state}
    other:=actual
    rows:=optimized_memory_trace_outcomes(&actual,callers,entry,group,kind,individual,graphs,initial,
                                        show_allocator_call,retain,require_allocator,cache)
    c:=&s.index.conditions
    n,m,limited:=len(c.nodes),len(c.conjunctions),c.limited
    scratch:=context.allocator if retain.procedure!=nil else retain
    expected:=reference_memory_trace_outcomes(&other,callers,entry,group,kind,individual,graphs,initial,
                                           show_allocator_call,scratch,require_allocator)
    assert(n==len(c.nodes) && m==len(c.conjunctions) && limited==c.limited)
    assert(actual.limited==other.limited && len(rows)==len(expected))
    for x,i in rows {
        a,b:=x,expected[i]
        for a.path!=nil && b.path!=nil {
            assert(a.path.call==b.path.call)
            a.path=a.path.outer; b.path=b.path.outer
        }
        assert(a==b)
    }
    s.limited=s.limited || actual.limited
    return rows
}
"""
    path.write_text(source)
    path = engine/"memory_overview.odin"
    source = replace_once(path.read_text(), "    pending_names:=make([dynamic]Memory_Name_Request)", """
    expected_names:=make([][]Memory_Outcome,len(idx.allocations))
    expected_limits:=make([]bool,len(idx.allocations))
    expected_limited:=false
    name_allocator:=context.allocator
    pending_names:=make([dynamic]Memory_Name_Request)""")
    call = "            memory_name_results(&s,alloc,memory.outcomes[:],i,&pending_names,&name_rows)"
    source = replace_once(source, call, """
            expected_names[i]=slice.clone(memory.outcomes[:],name_allocator)
            expected_search:=Cleanup_Search{index=idx,first_state=s.first_state}
            reference_memory_name_results(&expected_search,alloc,expected_names[i])
            expected_limits[i]=expected_search.limited
            expected_limited=expected_limited || expected_search.limited
""" + call)
    call = "    memory_name_retries(&s,&o,pending_names[:],&work)"
    source = replace_once(source, call, """
    named_search:=Cleanup_Search{index=idx,first_state=s.first_state}
    memory_name_retries(&named_search,&o,pending_names[:],&work,expected_limits)
    assert(named_search.limited==expected_limited)
    s.limited=s.limited || named_search.limited
    for names,i in expected_names {
        for x,j in names { assert(x.result==o.allocations[i].outcomes[j].result) }
    }
    fmt.println("VERIFIED_OUTCOMES",len(idx.allocations),len(pending_names))
""")
    source = replace_once(source, "            relevant_groups:=groups_by_arena[alloc.arena]", """
            relevant_groups:=groups_by_arena[alloc.arena]
            member:=0
            for &candidate,gi in groups {
                if candidate.index<0 || alloc.arena not_in candidate.origins.frames { continue }
                assert(member<len(relevant_groups) && relevant_groups[member]==gi)
                member+=1
            }
            assert(member==len(relevant_groups))
""")
    path.write_text(source)
    path = engine/"memory_name_slices.odin"
    source = replace_once(path.read_text(), "work:^mem.Dynamic_Arena)",
                          "work:^mem.Dynamic_Arena,expected_limits:[]bool)")
    source = replace_once(source, "            if retry.limited {", """
            assert(retry.limited==expected_limits[r.allocation])
            if retry.limited {""")
    path.write_text(source)
    return driver


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("project", type=Path)
    parser.add_argument("--compare-transfers", action="store_true", help="also check each eligible flow against the direct solver")
    args = parser.parse_args()
    pin = (HERE/"equivalence/reference.txt").read_text().strip()
    with tempfile.TemporaryDirectory(prefix="odviser-query-check-") as folder:
        root = Path(folder)
        driver = stage(root, pin)
        binary = root/("verify.exe" if sys.platform=="win32" else "verify")
        flags = ["-define:ODVISER_VERIFY_TRANSFERS=true"] if args.compare_transfers else []
        subprocess.run(["odin","build",driver,"-o:speed","-define:ODVISER_MEMORY_BENCH=true",*flags,
                        "-define:ODVISER_VERIFY_OUTCOMES=true","-out:"+str(binary)], cwd=root, check=True)
        project = root/"source"
        project.mkdir()
        snapshot(args.project.resolve(strict=True), project)
        work = root/"work"
        work.mkdir()
        stats = measure([binary,project,work],root,800,8200*MIB,2560*MIB)
        lines = (root/"output.log").read_text(errors="replace").splitlines()
        checked = [s for s in lines if s.startswith("VERIFIED_OUTCOMES ")]
        reports = [s for s in lines if s.startswith("ODVISER_BENCH ")]
        if stats["status"]!="ok" or len(checked)!=1 or len(reports)!=1:
            raise SystemExit(str(stats)+"\n"+"\n".join(lines)[-1800:])
        data = json.loads(reports[0].split(" ", 1)[1])
        if data["cache_hit"] or data["errors"] or not data["allocations"]:
            raise SystemExit("expected fresh analysis with allocations and no catalog errors")
        # Both functions charge the same instrumentation once per comparison.
        pairs, extra = divmod(data["calls"]["trace_tasks"], 2)
        if extra or not pairs:
            raise SystemExit("expected paired trace calls")
        print(json.dumps(dict(reference=pin, dataset=fingerprint(project), checked=checked[0],
                              traces=pairs, outcomes=data["outcomes"],
                              names=data["calls"]["name_probe"], limits=data["limits"],
                              transfers={k:v for k,v in data["counts"].items() if k.startswith("transfer_")}),indent=2))


if __name__ == "__main__":
    main()
