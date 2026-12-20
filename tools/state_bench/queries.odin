package main

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:slice"
import "core:time"
import e "../../src/engine"

// Sample the same keys as the raw baseline. Measure an additional batch for
// the largest direct list, breaking ties by the first site in source order.
measure_queries :: proc(idx:^e.State_Index,keys:[]e.State_Target) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena,runtime.heap_allocator(),runtime.heap_allocator())
    defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    largest:e.State_Target
    for key in keys {
        if len(idx.by_target[key])>len(idx.by_target[largest]) { largest=key }
    }
    sample,large:[200]i64
    hits,writers,large_hits,rejected:=0,0,0,0
    if len(keys)>0 {
        for pass in 0..<2 {
            for i in 0..<len(sample) {
                key:=keys[i*len(keys)/len(sample)] if pass==0 else largest
                mem.dynamic_arena_free_all(&arena)
                tick:=time.tick_now()
                result:=e.state_query(idx,key)
                elapsed:=i64(time.tick_since(tick))
                if result.status!=.Ready { rejected+=1 }
                if pass==0 {
                    sample[i]=elapsed
                    hits+=len(result.occurrences)
                    writers+=result.writers
                } else {
                    large[i]=elapsed
                    large_hits=len(result.occurrences)
                }
            }
        }
        slice.sort(sample[:]); slice.sort(large[:])
    }
    fmt.printf("grouped_p95_us=%.2f grouped_hits=%d grouped_writers=%d large_p95_us=%.2f large_hits=%d rejected=%d\n",
        f64(sample[189])/1000,hits,writers,f64(large[189])/1000,large_hits,rejected)
    if largest.owner!=nil { fmt.printf("Largest direct list: %s.%s%s%s\n",largest.owner.package_name,largest.owner.name,"." if largest.field!="" else "",largest.field) }
}

print_group :: proc(result:^e.State_Query_Result,group:e.State_Group) {
    if len(group.indices)==0 { return }
    if group.entry==nil { fmt.println("Package initialization") }
    else { fmt.printf("%s.%s  writes=%d reads=%d\n",group.entry.package_name,group.entry.name,group.writes,group.reads) }
    for i in group.indices {
        row:=result.occurrences[i]
        s:=row.site
        fmt.printf("  %s:%d:%d  %v  %v  %s",s.source.file,s.source.line,s.source.column,s.kind,s.root,s.path)
        if row.op!="" { fmt.printf(" %s",row.op) }
        if row.rhs!="" { fmt.printf(" %s%s", "= " if s.kind==.Initialize else "",row.rhs) }
        if row.evidence==.Whole_Value { fmt.print(" (whole-value replacement)") }
        if s.conditional { fmt.print(" (conditional)") }
        if s.deferred { fmt.print(" (deferred)") }
        fmt.println()
    }
}

print_query :: proc(idx:^e.State_Index,key:e.State_Target) {
    result:=e.state_query(idx,key)
    if result.status!=.Ready { fmt.eprintln("Cannot select declaration:",result.status); os.exit(2) }
    fmt.printf("%s · writers=%d readers=%d occurrences=%d · active project sources, tests excluded\n",
        result.scope_label,result.writers,result.readers,len(result.occurrences))
    if result.empty_message!="" { fmt.println(result.empty_message) }
    if result.calls_untraced { fmt.println("Direct accesses only. Effects through calls and aliases are untraced.") }
    if result.unbound_stores>0 { fmt.printf("Project stores without a resolved destination or record type=%d\n",result.unbound_stores) }
    if result.project_incomplete {
        fmt.printf("Project gaps=%d unresolved selector destinations=%d same spelling=%d\n",
            len(result.project_gaps),result.unresolved_destinations,len(result.possible_destinations))
        for candidate in result.possible_destinations {
            gap:=candidate.gap
            fmt.printf("  Possible destination only: %s:%d:%d  %s\n",gap.source.file,gap.source.line,gap.source.column,gap.reason)
        }
    }
    print_group(&result,result.package_initialization)
    for group in result.procedures { print_group(&result,group) }
}

// Isolate a field tab's first Through calls request. Each sample starts
// with an empty result arena and shares a ready, unmodified State index.
measure_field_examples :: proc(idx:^e.State_Index,keys:[]e.State_Target) {
    fields:[dynamic]e.State_Target
    for key in keys { if key.field!="" { append(&fields,key) } }
    if len(fields)==0 { fmt.eprintln("No fields to sample"); os.exit(2) }
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena,runtime.heap_allocator(),runtime.heap_allocator())
    defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    elapsed:[200]i64
    examples,inputs,limited:=0,0,0
    for &ns,i in elapsed {
        target:=fields[i*len(fields)/len(elapsed)]
        mem.dynamic_arena_free_all(&arena)
        start:=time.tick_now()
        found:=e.state_field_examples(idx,target)
        ns=i64(time.tick_since(start))
        if found.status!=.Ready { fmt.eprintln("Field query failed",found.status); os.exit(2) }
        examples+=len(found.examples)
        inputs+=found.inputs
        if found.limited { limited+=1 }
    }
    slice.sort(elapsed[:])
    fmt.printf("field_samples=%d field_p50_us=%.2f field_p95_us=%.2f field_max_us=%.2f examples=%d inputs=%d limited=%d\n",
        len(elapsed),f64(elapsed[99])/1000,f64(elapsed[189])/1000,f64(elapsed[199])/1000,examples,inputs,limited)
}
