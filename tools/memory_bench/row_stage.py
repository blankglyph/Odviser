"""Patch a disposable source copy only. Fail closed on changed instrumentation anchors."""
from pathlib import Path
import subprocess


FIELDS = """
dependencies finish after_index before_drop arena_drop after_drop stream producers synthetic body_edges
directory recheck admission capture replay rejected eligible rejected_shape identity bind_ns binds bound
extend_ns probes samples matches detached detach_bytes forward_new reverse_new batch buffered
grow_bytes copy_bytes allocations detail_bytes usage pack publish audit slab_bytes promotions
refs retire retired_refs retired_blocks prior_capacity before_freeze after_freeze leaf_wire
manifest collect blocks compacted source_growth source_copy prior_growth
""".split()


def stage(folder, check=False):
    from rows import ROOT, FLAGS, WINDOWS, snapshot
    src = folder/"src"/"engine"
    snapshot(ROOT/"src"/"engine", src)
    driver = folder/"tools"/"probe"
    driver.mkdir(parents=True)
    (driver/"main.odin").write_bytes(Path(__file__).with_name("row_probe.odin.in").read_bytes())
    instrument(src)
    exe = folder/("probe.exe" if WINDOWS else "probe")
    cmd = ["odin","check","tools/probe",FLAGS[1]] if check else ["odin","build","tools/probe",*FLAGS,"-out:"+str(exe)]
    subprocess.run(cmd,cwd=folder,check=True)
    return exe


def instrument(src):
    (src/"row_diag.odin").write_text("package engine\nvariant:string\ndiag:struct {\n" +
        "".join(f"    {k}:int,\n" for k in FIELDS) + "}\n", encoding="utf8")

    def patch(name, *changes):
        p = src/(name+".odin")
        s = p.read_text(encoding="utf8")
        for old, new in changes:
            if s.count(old) != 1:
                raise ValueError((name, old, s.count(old)))
            s = s.replace(old, new)
        p.write_text(s, encoding="utf8")

    patch("memory_leaf",
        ("pos,exists:=inc.by_entry[r.entry]", """if variant=="walk" { return false }
    t0:=bench_now()
    defer { diag.admission+=int(bench_now()-t0) }
    pos,exists:=inc.by_entry[r.entry]"""),
        ("!memory_leaf_eligible(r,e) { return false }", """!memory_leaf_eligible(r,e) { diag.rejected+=1; return false }
    diag.eligible+=1"""),
        ("memory_leaf_replay(r,e,&c,old)", "tr:=bench_now(); memory_leaf_replay(r,e,&c,old)"),
        ("memory_leaf_keep(inc,summary,old)", """memory_leaf_keep(inc,summary,old)
        diag.replay+=int(bench_now()-tr); t0+=bench_now()-tr"""),
        ("!memory_leaf_shape(e) { return false }", "!memory_leaf_shape(e) { diag.rejected_shape+=1; return false }"),
        ("cleanup_statement(r,e.body)", """diag.admission+=int(bench_now()-t0)
    cleanup_statement(r,e.body)
    tc:=bench_now(); defer { diag.capture+=int(bench_now()-tc); t0=bench_now() }"""))
    # The retired ownership stream is reconstructed in this diagnostic
    # copy only. Charge entries only for actually executed link producers.
    patch("cleanup_review",
        ("        rows.out.links+=1", """        if variant!="streamless" {
            old_cap:=cap(rows.out.sources)
            append(&rows.out.sources,from)
            if cap(rows.out.sources)!=old_cap { diag.source_growth+=1; diag.source_copy+=old_cap*size_of(int) }
        }
        rows.out.links+=1"""))
    patch("cleanup_graph",
        ("detail:=new(Cleanup_Arc_Detail,allocator)", "diag.detail_bytes+=size_of(Cleanup_Arc_Detail); detail:=new(Cleanup_Arc_Detail,allocator)"),
        ("reverse.detail=new(Cleanup_Arc_Detail,allocator)", "diag.detail_bytes+=size_of(Cleanup_Arc_Detail); reverse.detail=new(Cleanup_Arc_Detail,allocator)"),
        ("copy(buffer,row.buffer);", """diag.allocations+=1; diag.grow_bytes+=len(buffer)*size_of(Cleanup_Arc)
        diag.copy_bytes+=len(row.buffer)*size_of(Cleanup_Arc)
        copy(buffer,row.buffer);"""),
        ("if len(b.links)==0 { return }", "if len(b.links)==0 { return }; diag.buffered+=len(b.links); diag.batch+=1"),
        ("block:=make([]Cleanup_Arc,size if idx.row_build==nil else 0,", "diag.allocations+=1; diag.grow_bytes+=size*size_of(Cleanup_Arc)\n    block:=make([]Cleanup_Arc,size if idx.row_build==nil else 0,"),
        ("copy(block[:n],row.buffer[:row.count])", "diag.copy_bytes+=row.count*size_of(Cleanup_Arc); copy(block[:n],row.buffer[:row.count])"))
    patch("memory_rows",
        ("Memory_Row_Image :: struct {", "Memory_Row_Image :: struct {\n    sources:[dynamic]int,"),
        ("out.producers.allocator=runtime.heap_allocator()", "out.producers.allocator=runtime.heap_allocator()\n    out.sources.allocator=runtime.heap_allocator()"),
        ("delete(image.producers)", "delete(image.sources)\n    delete(image.producers)"),
        ("memory_rows_destroy :: proc(image:^Memory_Row_Image) {", """memory_rows_destroy :: proc(image:^Memory_Row_Image) {
    st:=bench_now(); defer { diag.retire+=int(bench_now()-st) }"""),
        ("if sync.atomic_sub", "diag.retired_refs+=1; if sync.atomic_sub"),
        ("delete(b.arcs,heap)", "diag.retired_blocks+=1; delete(b.arcs,heap)"),
        ("if old!=nil && old.configuration", 'if variant!="repack" && old!=nil && old.configuration'),
        ("for b.bound<=last {", """diag.binds+=1
    sample:=(diag.binds%1021)==1
    st:i64
    if sample { st=bench_now() }
    for b.bound<=last {
        if b.bound%len(Memory_Prior_Page)==0 && len(b.prior)==cap(b.prior) { diag.prior_growth+=cap(b.prior)*size_of(int) }"""),
        ("memory_prior_append(b,id)\n    }", "memory_prior_append(b,id); diag.bound+=1\n    }\n    if sample { diag.bind_ns+=int(bench_now()-st) }"),
        ("key:=Memory_Row_Key{kind=kind}", "st:=bench_now(); defer { diag.identity+=int(bench_now()-st) }; key:=Memory_Row_Key{kind=kind}"),
        ("f:=memory_rows_extend", """diag.probes+=1
    sample:=(diag.probes%1021)==1
    st:i64
    if sample { st=bench_now(); diag.samples+=1 }
    f:=memory_rows_extend"""),
        ("if f && r {", """if sample { diag.extend_ns+=int(bench_now()-st) }
    if !f { diag.forward_new+=1 }
    if !r { diag.reverse_new+=1 }
    if f && r {"""),
        ("n:=row.count", """n:=row.count
    accepted:=false
    defer {
        if accepted { diag.matches+=1 }
        else if n>0 && raw_data(row.buffer)==raw_data(prior.arcs) {
            diag.detached+=1; diag.detach_bytes+=n*size_of(Cleanup_Arc)
        }
    }"""),
        ("row.buffer=prior.arcs[:n+1]", "accepted=true; row.buffer=prior.arcs[:n+1]"),
        ("out.values=idx.next", """out.values=idx.next
    diag.prior_capacity=len(b.prior)*size_of(Memory_Prior_Page)+len(b.wide)*size_of(Memory_Wide_Page)
    diag.before_freeze=bench_resident()
    lap:=bench_now()"""),
        ("if n<total/2 { usage[slab]={}; continue }", 'if variant!="loose" && n<total/2 { usage[slab]={}; diag.compacted+=n; continue }'),
        ("        out.pages[d]=make", "        if d==0 { diag.usage=int(bench_now()-lap); lap=bench_now() }\n        out.pages[d]=make"),
        ("sync.atomic_add(&slab.refs,1)", "sync.atomic_add(&slab.refs,1); diag.refs+=1"),
        ("slab:=new(Memory_Row_Block,heap)", "diag.blocks+=1; diag.slab_bytes+=count*size_of(Cleanup_Arc)+details*size_of(Cleanup_Arc_Detail)\n            slab:=new(Memory_Row_Block,heap)"),
        ("// Publish independent", "diag.pack=int(bench_now()-lap); lap=bench_now()\n    // Publish independent"),
        ("when MEMORY_BENCH {\n        bench_storage.image", "diag.publish=int(bench_now()-lap); lap=bench_now()\n    when MEMORY_BENCH {\n        bench_storage.image"),
        ("idx.row_build=nil", "diag.audit=int(bench_now()-lap); diag.after_freeze=bench_resident()\n    idx.row_build=nil"))
    patch("memory_partitions",
        ("memory_wire_dependencies(&w,&idx.increment.current)", "t0:=bench_now(); memory_wire_dependencies(&w,&idx.increment.current); diag.leaf_wire=int(bench_now()-t0)"),
        ("if !memory_publish_file(path,manifest,owner,stop)", "tm:=bench_now()\n    if !memory_publish_file(path,manifest,owner,stop)"),
        ("memory_collect_parts(&w)", "diag.manifest=int(bench_now()-tm); tm=bench_now()\n    memory_collect_parts(&w); diag.collect=int(bench_now()-tm)"))
