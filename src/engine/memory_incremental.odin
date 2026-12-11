package engine

import "base:runtime"
import "core:hash"
import "core:hash/xxhash"
import ast "core:odin/ast"
import "core:mem"
import "core:strings"
import "core:sync"

// This section has its own string dictionary and no graph pointers.
Memory_Dependencies :: struct {
    configuration, exact, equivalent:u64,
    walks:[dynamic]Memory_Solved_Walk,
    procedures:[dynamic]Memory_Procedure_Answer,
    bodies:[dynamic]Memory_Body_Summary,
    leaf_revision:int,
    leaves:[dynamic]Memory_Leaf,
    group:Memory_Procedure_Group `memory_cache:"transient"`,
}
Memory_Solved_Walk :: struct {
    query:u64,
    dependencies:[]int,
    states:[][2]int, // ordered (entry fact, reached fact), including open frames
    parents:[][3]int, // target -> (calling entry, signed call)
}
Memory_Increment :: struct {
    arena:mem.Dynamic_Arena,
    current:Memory_Dependencies,
    prior:map[u64]^Memory_Solved_Walk,
    remaining,answer_space:int,
    traces,trace_hits,body_hits:int,
    old_leaves:[]Memory_Leaf,
    recording:^Memory_Leaf_Capture,
    prior_group:Memory_Procedure_Group,
    group_capture:^Memory_Group_Capture,
    group_hits,group_checked,group_leaves:int,
    walked,replayed,verified,leaf_bytes,replayed_links,resident_only:int,
    bodies:map[u64]^Memory_Body_Summary,
    by_entry:map[int]int,
    present:map[u64]bool,
    answers:map[u64]^Memory_Procedure_Answer,
    active,trivia:bool,
    candidates,hits,saved:int,
}
memory_finish_increment :: proc(inc:^Memory_Increment) {
    if inc.active { mem.dynamic_arena_destroy(&inc.arena) }
    inc^={}
}

memory_wire_dependencies :: proc(w:^Memory_Wire,data:^Memory_Dependencies) {
    memory_wire_value(w,data,memory_wire_plan(w,type_info_of(Memory_Dependencies)),0)
    when MEMORY_GROUPS { memory_wire_value(w,&data.group,memory_wire_plan(w,type_info_of(Memory_Procedure_Group)),0) }
}

// Preserve every byte through the final source line containing code.
// Trailing whole-line comments and blank lines cannot shift any site.
// Do not generalize this to token equality: sites can contain verbatim text
// and labels can embed file offsets, line numbers or column numbers.
memory_equivalent_key :: proc(c:^Catalog,tests:bool,stop:^bool)->u64 {
    if len(c.diagnostics)!=0 || len(c.files)!=len(c.sources) { return 0 }
    normalized:=make(map[string][2]u64)
    for file,i in c.files {
        source:=c.sources[i]
        if file==nil || file.fullpath!=source.path || i64(len(file.src))!=source.size { return 0 }
        if stop!=nil && sync.atomic_load(stop) { return 0 }
        src:=file.src
        n:=len(src)
        for n>0 {
            end:=n
            if src[end-1]=='\n' { end-=1 }
            start:=strings.last_index_byte(src[:end],'\n')+1
            line:=strings.trim_space(src[start:end])
            if line!="" && (!strings.has_prefix(line,"//") || strings.has_prefix(line,"//+")) { break }
            n=start
        }
        if n==len(src) { continue }
        // A line starting with // inside a multiline literal is code.
        // Require a suffix strictly beyond the parser's declarations.
        if len(file.decls)==0 { continue }
        for decl in file.decls { if decl==nil || decl.end.offset>n { return 0 } }
        normalized[file.fullpath]={u64(n),hash.fnv64a(transmute([]u8)src[:n])}
    }
    return memory_cache_key(c,tests,normalized)
}

// Called after an exact miss. Prior data is scratch for this generation,
// never a published index. A malformed prefix is just a cold start.
memory_prepare_increment :: proc(inc:^Memory_Increment,c:^Catalog,tests:bool,path:string,key:u64,idx:^Cleanup_Index,o:^Memory_Overview,stop:^bool=nil)->bool {
    if path=="" || c.cancelled || c.syntax_stale || c.unreadable_source!="" || c.syntax_pending ||
       stop!=nil && sync.atomic_load(stop) { return false }
    heap:=runtime.heap_allocator()
    mem.dynamic_arena_init(&inc.arena,heap,heap)
    inc.active=true
    inc.remaining=MEMORY_SAVED_STATES
    inc.answer_space=262144
    settings:=Catalog{root=c.root,build_target=c.build_target,analysis_configuration=c.analysis_configuration,build_defines=c.build_defines}
    inc.current.configuration=memory_cache_key(&settings,tests)
    inc.current.exact=key
    inc.current.leaf_revision=MEMORY_LEAF_REVISION
    scratch:mem.Dynamic_Arena
    mem.dynamic_arena_init(&scratch,heap,heap); defer mem.dynamic_arena_destroy(&scratch)
    w:=Memory_Wire{reading=true,stop=stop}
    memory_wire_init(&w,&scratch); defer memory_wire_destroy(&w)
    old:u64
    prior:Memory_Dependencies
    {
        context.allocator=w.scratch
        inc.current.equivalent=memory_equivalent_key(c,tests,stop)
        w.storage.dir=cat(path,".parts")
        if validate_plain_path(path)!="" || validate_plain_path(w.storage.dir)!="" ||
           !memory_read_manifest(&w,path,0,&old) || w.storage.records[0].section!=.Dependencies { return false }
        // Bound all counts against the prefix itself, never the graph payload.
        w.unread=0
        for p in w.storage.records {
            if p.section!=.Dependencies { break }
            w.unread+=int(p.size)
        }
        w.budget=w.unread*16
        context.allocator=mem.dynamic_arena_allocator(&inc.arena)
        memory_section(&w,.Dependencies)
        memory_wire_dependencies(&w,&prior)
        if memory_wire_stopped(&w) || memory_wire_remaining(&w)!=0 || prior.exact!=old ||
           prior.configuration!=inc.current.configuration { return false }
        if prior.leaf_revision==MEMORY_LEAF_REVISION { inc.old_leaves=prior.leaves[:]; inc.prior_group=prior.group }
        for &body in prior.bodies { inc.bodies[body.identity]=&body }
        for &row in prior.walks { inc.prior[row.query]=&row }
        for &answer in prior.procedures { inc.answers[answer.input]=&answer }
    }
    if prior.equivalent==0 || prior.equivalent!=inc.current.equivalent { return false }
    inc.trivia=load_memory_cache(path,old,idx,o,stop)
    if inc.trivia { bench_add(.incremental_trivia,1) }
    return inc.trivia
}

// This summary is deliberately prior to name resolution. The ownership
// visitor consumes syntax only. Re-resolve every pair against the current
// receiver type, layout, aliases and selected declarations on every edit.
Memory_Body_Summary :: struct {
    identity:u64,
    key,signature,body:string,
    cleanup:bool,
    leaf:int, // one-based within the same dependency section
    pairs:[][2]Ownership_Selector,
}

// A digest selects one candidate. Verify its whole syntax witness before
// using any cleanup flag, ownership pair or portable leaf.
memory_body_prior :: proc(inc:^Memory_Increment,current:^Memory_Body_Summary)->^Memory_Body_Summary {
    old:=inc.bodies[current.identity]
    if old==nil || old.key!=current.key || old.signature!=current.signature || old.body!=current.body { return nil }
    return old
}

memory_body_cleanup :: proc(b:^Cleanup_Builder,e:^Catalog_Entry,entry:int)->bool {
    body:=source_slice(e.file,e.body)
    inc:=b.index.increment
    id:u64
    if inc!=nil && body!="" {
        bench_add(.incremental_bodies,1)
        context.allocator=mem.dynamic_arena_allocator(&inc.arena)
        id=index_order_append(index_order_append(0,e.key),e.signature)
        id=xxhash.XXH64(transmute([]u8)body,id)
        inc.by_entry[entry]=len(inc.current.bodies)
        witness:=Memory_Body_Summary{identity=id,key=e.key,signature=e.signature,body=body}
        if previous:=memory_body_prior(inc,&witness); previous!=nil {
            inc.body_hits+=1
            bench_add(.incremental_body_hits,1)
            fresh:=previous^
            fresh.leaf=0
            append(&inc.current.bodies,fresh)
            return previous.cleanup
        }
    }
    cleanup:=strings.contains(body,"free_all") || strings.contains(body,"arena_reset") || strings.contains(body,"_destroy") ||
             strings.contains(body,"temp_end") || strings.contains(body,"TEMP_GUARD") || strings.contains(body,"end_arena_temp")
    if inc!=nil && body!="" {
        context.allocator=mem.dynamic_arena_allocator(&inc.arena)
        append(&inc.current.bodies,Memory_Body_Summary{identity=id,key=e.key,signature=e.signature,body=body,cleanup=cleanup})
    }
    return cleanup
}

memory_body_ownership :: proc(b:^Cleanup_Builder,e:^Catalog_Entry,entry:int)->[][2]Ownership_Selector {
    inc:=b.index.increment
    row:^Memory_Body_Summary
    if inc!=nil {
        if index,ok:=inc.by_entry[entry]; ok {
            row=&inc.current.bodies[index]
            if memory_body_prior(inc,row)!=nil {
                // Rules and evidence may outlive the replay arena.
                pairs:=make([][2]Ownership_Selector,len(row.pairs),b.scratch)
                for pair,i in row.pairs {
                    for field,j in pair { pairs[i][j]={strings.clone(field.base),strings.clone(field.name)} }
                }
                return pairs
            }
        }
    }
    d:=Ownership_Discovery{flags=make([dynamic]Ownership_Selector,b.scratch),pairs=make(map[[2]Ownership_Selector]bool,b.scratch)}
    visitor:=ast.Visitor{visit=ownership_visit,data=&d}; ast.walk(&visitor,e.body)
    allocator:=b.scratch
    if row!=nil { allocator=mem.dynamic_arena_allocator(&inc.arena) }
    pairs:=make([][2]Ownership_Selector,len(d.pairs),allocator)
    i:=0
    for pair in d.pairs { pairs[i]=pair; i+=1 }
    if row!=nil { row.pairs=pairs }
    return pairs
}
