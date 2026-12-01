package main

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:slice"
import "core:time"
import e "../../src/engine"

// Read-only cost probe. The optional --sites prints the same query results
// used for timings, without including printing in the per-selection latency.
main :: proc() {
    if len(os.args)<2 || len(os.args)>3 || len(os.args)==3 && os.args[2]!="--sites" {
        fmt.eprintln("Expected SOURCE [--sites]"); os.exit(2)
    }
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    c:=e.build_catalog(e.absolute_path(os.args[1]),&e.Config{odin_root=ODIN_ROOT})
    for d in c.diagnostics { if !d.warning { fmt.eprintln(d.source.file,d.message); os.exit(1) } }
    idx:=e.build_cleanup_index(&c); o:=e.memory_overview(&idx,&c)
    started:=time.tick_now()
    lookup:=e.memory_evidence_index(&idx,&o)
    fmt.printf("Evidence lookup %v; %d source annotations\n",time.tick_since(started),len(idx.evidence))
    requests:=[dynamic]e.Memory_Evidence_Selection{}
    for a,i in o.allocations { for _,j in a.outcomes { append(&requests,e.Memory_Evidence_Selection{.Outcome,i,j}) } }
    outcomes:=len(requests)
    for _,i in o.warnings { append(&requests,e.Memory_Evidence_Selection{.Warning,i,0}) }
    durations:=make([dynamic]time.Duration,0,len(requests))
    stops:=make(map[e.Memory_Evidence_Stop]int)
    total:time.Duration; max_work:=0
    lifetimes:[e.Memory_Fate][e.Memory_Lifetime_State]int
    for selection in requests {
        context.allocator=runtime.heap_allocator()
        start:=time.tick_now(); r:=e.memory_evidence(&lookup,selection); elapsed:=time.tick_since(start)
        append(&durations,elapsed); total+=elapsed; stops[r.stop]+=1; max_work=max(max_work,r.work)
        if selection.kind==.Outcome && e.memory_managed_fate(r.fate) {
            saved:=o.allocations[selection.index].outcomes[selection.outcome].lifetime
            if saved!=r.lifetime || saved.state==.None {
                fmt.eprintln("Allocator lifetime disagrees with selected path",selection,saved,r.lifetime); os.exit(1)
            }
            lifetimes[r.fate][saved.state]+=1
        }
        if len(os.args)==3 {
            fmt.printf("%v %d/%d %v allocator=%d call=%d %v (%d)\n",selection.kind,selection.index,selection.outcome,r.fate,r.allocator,r.call,r.stop,r.work)
            for s in r.steps { fmt.printf("  %v %s:%d %s [guard=%d call=%d]\n",s.kind,c.entries[s.site.entry].name,s.site.source.line,s.site.text,s.site.guard,s.call) }
        }
        delete(r.steps)
    }
    if len(durations)==0 { fmt.eprintln("No selections"); os.exit(1) }
    slice.sort(durations[:])
    fmt.printf("%d outcomes, %d warnings/notes; total %v, median %v, p95 %v, max %v; max work %d/%d\n",outcomes,len(o.warnings),total,durations[len(durations)/2],durations[(len(durations)-1)*95/100],durations[len(durations)-1],max_work,e.MEMORY_EVIDENCE_WORK_LIMIT)
    for stop in e.Memory_Evidence_Stop { if stops[stop]!=0 { fmt.println(stop,stops[stop]) } }
    for fate in ([2]e.Memory_Fate{.Temp,.Arena}) {
        for state in e.Memory_Lifetime_State {
            if state!=.None { fmt.println(fate,e.memory_lifetime_label(state),lifetimes[fate][state]) }
        }
    }
}
