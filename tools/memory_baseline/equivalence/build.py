"""Stage the app, substituting a headless main and scheduler probes in the copy."""
import hashlib
import os
from pathlib import Path
import shutil
import subprocess

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]


def patch(path, old, new):
    source = path.read_text(encoding="utf8")
    if source.count(old) != 1:
        raise ValueError(f"Review equivalence adapter for {path.name}: {old!r}")
    path.write_text(source.replace(old, new), encoding="utf8")


def stage(root, folder):
    src = folder / "src"
    shutil.copytree(root / "src", src, ignore=shutil.ignore_patterns(".odviser", ".git", "build"))
    runtime = "tests/fixtures/memory_runtime"
    shutil.copytree(root/runtime, folder/runtime)
    app, engine = src / "app", src / "engine"
    patch(app/"main.odin", "main :: proc() {", "interactive_main :: proc() {")
    for name in ("capture", "views", "schedule"):
        dest = engine if name == "schedule" else app
        shutil.copyfile(HERE/(name+".odin.in"), dest/("equivalence_"+name+".odin"))
    if (engine/"memory_incremental.odin").exists():
        views = app/"equivalence_views.odin"
        patch(views, '    if hit!=(os.args[4]=="cached")', """    inc:e.Memory_Increment
    defer e.memory_finish_increment(&inc)
    if !hit && os.args[4]!="clean" { hit=e.memory_prepare_increment(&inc,a.catalog,a.include_tests,file,key,&v.index,&v.overview) }
    if os.args[4]!="edit" && hit!=(os.args[4]=="cached")""")
        patch(views, 'v.index=e.build_cleanup_index(a.catalog,a.include_tests)', 'v.index=e.build_cleanup_index(a.catalog,a.include_tests,increment=&inc)')
        patch(views, 'emit("execution","hit",hit,', 'emit("execution","hit",hit,"bodies",len(inc.current.bodies),"body_hits",inc.body_hits,"traces",inc.traces,"trace_hits",inc.trace_hits,"reused",inc.hits,"candidates",inc.candidates,"saved_states",inc.saved,"trivia",inc.trivia,')
        if (engine/"memory_leaf.odin").exists():
            patch(views, '"bodies",len(inc.current.bodies)', '"walked",inc.walked,"replayed",inc.replayed,"verified",inc.verified,"captured",len(inc.current.leaves),"bodies",len(inc.current.bodies)')
        if (engine/"memory_group.odin").exists():
            patch(views, '"verified",inc.verified', '"verified",inc.verified,"group_hits",inc.group_hits,"group_checked",inc.group_checked')
        if (engine/"memory_rows.odin").exists():
            patch(views, "main :: proc() {", (HERE/"rolling.odin.in").read_text(encoding="utf8"))
            # Scope projections, memoized paths and invalidation selections
            # own heap arenas independently of the enclosing catalog arena.
            init = "mem.dynamic_arena_init(&v.index_arena); mem.dynamic_arena_init(&v.result_arena)"
            patch(views, init, init+"\n    defer clear_cleanup_review(v)")
            patch(views, "    a:=new(Editor)", """    if workers>0 { e.eq_workers=workers; e.eq_seed=seed }
    var_rows:^e.Memory_Row_Image
    current:e.Memory_Row_Image
    if os.args[4]!="clean" { var_rows=&current }
    a:=new(Editor)""")
            patch(views, 'increment=&inc)', '''increment=&inc,previous_rows=&eq_previous,rows=var_rows)
        e.memory_rows_destroy(&eq_previous)
        eq_previous=current''')
            patch(views, '"walked",inc.walked', '"forward_rows",current.shared_forward,"backward_rows",current.shared_backward,"link_hits",current.shared_links,"walked",inc.walked')
            if (engine/"memory_identity.odin").exists():
                patch(views, '"forward_rows",current.shared_forward', '"translated",current.translated,"translated_arcs",current.translated_arcs,"row_live",current.live_bytes,"row_dead",current.obsolete_bytes,"identity_bytes",current.identity_bytes,"forward_rows",current.shared_forward')
            if (engine/"memory_contributions.odin").exists():
                patch(views, '"translated",current.translated', '"attached",current.attached,"attached_edges",current.attached_edges,"external_shared",current.external_shared,"translated",current.translated')
    adaptive = (engine/"memory_workers.odin").exists()
    for name, task in [("catalog", "index:=sync.atomic_add(&work.next,1)"),
                       ("memory_parallel_searches", "i:=sync.atomic_add(&job.next,1)"),
                       ("memory_order", "i:=sync.atomic_add(&job.next,1)"),
                       ("memory_evidence", "i:=sync.atomic_add(&b.next,1)"),
                       ("memory_scope_traces", "i:=sync.atomic_add(&b.next,1)")]:
        path = engine/(name+".odin")
        if adaptive and name != "catalog":
            bound = {"memory_parallel_searches":"job.tasks", "memory_order":"job.allocations"}.get(name, "b.jobs")
            patch(path, task, task+f"; i=eq_order(i,len({bound}))")
            join = "for t in threads { thread.join(t); thread.destroy(t) }"
            # Searches and closures share one source file.
            if name == "memory_parallel_searches":
                patch(path, "slot:=sync.atomic_add(&batch.next,1)",
                      "slot:=sync.atomic_add(&batch.next,1); slot=eq_order(slot,len(batch.seeds))")
                patch(path, "if idx.next>=32768", "if eq_workers>0 || idx.next>=32768")
                join += "\n    bench_end(.search_batch,batch_clock)"
            patch(path, join, join+"; eq_peak=max(eq_peak,1+len(threads))")
            continue
        patch(path, task, task+"; eq_jitter("+task.split(":")[0]+")")
        if name != "memory_evidence":
            normal = "os.get_processor_core_count()" + ("" if name == "catalog" else "-1")
            patch(path, normal, f"eq_count({normal})")
    if adaptive:
        path = engine/"memory_workers.odin"
        patch(path, "requested:=0", "requested:=eq_workers")
        # Exercise real readers on tiny fixtures. Keep CPU and pressure checks.
        patch(path, "if tasks/max(1,grain)<2", "if eq_workers>0 { return memory_worker_plan(memory_worker_ceiling(),tasks,1,memory_available_mib(),scratch) }\n    if tasks/max(1,grain)<2")
    hit = "if record:=load_index_record(cache,block); record!=nil {"
    patch(engine/"catalog.odin", hit, hit+" sync.atomic_add(&eq_cached_files,1)")


def build(root, folder, *, graph=False, release=False, state=False):
    stage(root, folder)
    if graph:
        app = folder/"src/app"
        capture = app/"equivalence_capture.odin"
        patch(capture, 'import "core:encoding/json"', 'import "core:encoding/json"\nimport "base:runtime"')
        patch(capture, '    row:=make(map[string]any)', '    context.allocator=runtime.heap_allocator()\n    row:=make(map[string]any)')
        patch(capture, 'use_enum_names=true', 'use_enum_names=true,sort_maps_by_key=true')
        shutil.copyfile(HERE/"graph.odin.in", app/"equivalence_graph.odin")
        patch(app/"equivalence_views.odin", '    emit("execution",', '    graph_dump(work,&v.index)\n    emit("execution",')
    if state:
        engine = folder/"src/engine"
        shutil.copyfile(HERE/"state.odin.in",engine/"equivalence_state.odin")
        codec = engine/"memory_cache.odin"
        patch(codec, "    if w.local_group {", "    if eq_state_file!=nil { eq_state_write(w); return }\n    if w.local_group {")
        patch(codec, "    if !w.reading {\n        it:=0", "    if eq_state_file!=nil { eq_state_map(w,m,p,depth); return }\n    if !w.reading {\n        it:=0")
        patch(codec, "    case .Graph: memory_wire_graph", "    case .Graph: if eq_state_file!=nil { return }; memory_wire_graph")
        views = folder/"src/app/equivalence_views.odin"
        patch(views, '    emit("config",', '    if os.args[7]=="state" { e.eq_state_dump(work,&v.index,&v.overview); emit("finished","ok",true); return }\n    emit("config",')
    exe = folder / ("capture.exe" if os.name == "nt" else "capture")
    flags = []
    if (folder/"src/engine/memory_group.odin").exists():
        for option in ("ODVISER_VERIFY_GROUPS", "ODVISER_MEMORY_GROUPS", "ODVISER_VERIFY_CONNECTED", "ODVISER_MEMORY_CONNECTED"):
            if os.environ.get(option) == "1":
                flags.append(f"-define:{option}=true")
    if (folder/"src/engine/memory_leaf.odin").exists():
        if os.environ.get("ODVISER_VERIFY_LEAVES") == "1":
            flags.append("-define:ODVISER_VERIFY_LEAVES=true")
    if (folder/"src/engine/cleanup_transfers.odin").exists() and os.environ.get("ODVISER_COMPARE_TRANSFERS") == "1":
        flags.append("-define:ODVISER_VERIFY_TRANSFERS=true")
    subprocess.run(["odin","build","src/app","-o:speed" if release else "-o:minimal","-out:"+str(exe),*flags], cwd=folder, check=True)
    if os.name == "nt":
        vendor = Path(subprocess.check_output(["odin", "root"], text=True).strip())/"vendor/sdl3"
        for name in ("SDL3.dll", "ttf/SDL3_ttf.dll"):
            shutil.copy2(vendor/name, folder)
    return exe


def fingerprint(root):
    h = hashlib.sha256()
    for path in sorted((root/"src").rglob("*.odin")):
        h.update(path.relative_to(root).as_posix().encode()+b"\0"+hashlib.sha256(path.read_bytes()).digest())
    return h.hexdigest()

