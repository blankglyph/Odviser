// Collect detailed counters in a separate process. The normal index timing
// uses the same code as the desktop without per-use timers or a tracker here.
package main

import "core:fmt"
import "core:mem"
import "core:os"
import "core:slice"
import "core:time"
import e "../../src/engine"

parameter_report :: proc(c:^e.Catalog,details:bool) {
    tracker:mem.Tracking_Allocator
    mem.tracking_allocator_init(&tracker,context.allocator)
    defer mem.tracking_allocator_destroy(&tracker)
    scratch:mem.Tracking_Allocator
    mem.tracking_allocator_init(&scratch,context.allocator)
    defer mem.tracking_allocator_destroy(&scratch)
    profile:=e.State_Parameter_Profile{storage=mem.tracking_allocator(&tracker),scratch=mem.tracking_allocator(&scratch)}
    idx:=e.build_state_index(c,{parameter_profile=&profile})
    if !idx.ready { fmt.eprintln("State index unavailable"); os.exit(2) }

    labels:[e.State_Parameter_Effect]int
    reasons:[e.State_Parameter_Reason]int
    uses,stores,unresolved,addresses:=0,0,0,0
    for &p in idx.parameters {
        labels[p.effect]+=1
        uses+=len(p.uses)
        for u in p.uses {
            if u.kind==.Address { addresses+=1 }
            if u.reason!=.None { reasons[u.reason]+=1; unresolved+=1 }
            else if u.kind==.Write || u.kind==.Read_Write { stores+=1 }
        }
    }
    // Sort pointers, never the index's backing array.
    ordered:=make([]^e.State_Parameter,len(idx.parameters))
    for &p,i in idx.parameters { ordered[i]=&p }
    slice.sort_by(ordered,proc(a,b:^e.State_Parameter)->bool {
        if a.binding.file!=b.binding.file { return a.binding.file<b.binding.file }
        return a.binding.offset<b.binding.offset
    })
    // Keep the generation's lookup table intact. Sample in source order.
    samples:[200]i64
    count:=len(idx.parameters)
    if count>0 {
        for &elapsed,i in samples {
            p:=ordered[i*count/len(samples)]
            tick:=time.tick_now()
            result,status:=e.state_parameter_query(&idx,p.key)
            elapsed=i64(time.tick_since(tick))
            if status!=.Ready || result!=p { fmt.eprintln("Parameter lookup mismatch"); os.exit(2) }
        }
        slice.sort(samples[:])
    }
    explanation:[200]i64
    if count>0 {
        for &elapsed,i in explanation {
            p:=ordered[i*count/len(explanation)]
            tick:=time.tick_now()
            trace:=e.state_parameter_explain(&idx,p.key,p.effect,32)
            elapsed=i64(time.tick_since(tick))
            if trace.status!=.Ready { fmt.eprintln("Parameter trace mismatch"); os.exit(2) }
            delete(trace.hops)
            delete(trace.path)
        }
        slice.sort(explanation[:])
    }
    bytes:=tracker.current_memory_allocated
    fmt.printf("formals=%d uses=%d stores=%d addresses=%d unresolved=%d direct=%d read_only=%d unknown=%d ",
        count,uses,stores,addresses,unresolved,labels[.Direct],labels[.Read_Only],labels[.Unknown])
    fmt.printf("indirect=%d resolved_args=%d unresolved_args=%d queue_visits=%d facts=%d propagation_ms=%.3f explanation_p95_us=%.3f ",
        labels[.Indirect],profile.resolved,profile.unresolved,profile.visits,profile.facts,
        time.duration_milliseconds(profile.propagate),f64(explanation[189])/1000)
    fmt.printf("parameter_bytes=%d bytes_per_formal=%.2f collect_ms=%.3f publish_ms=%.3f lookups=%d parameter_p95_us=%.3f",
        bytes,f64(bytes)/f64(max(count,1)),time.duration_milliseconds(profile.collect),
        time.duration_milliseconds(profile.publish),len(samples) if count>0 else 0,f64(samples[189])/1000)
    fmt.printf(" alias_edges=%d alias_merges=%d largest_set=%d limited_inputs=%d alias_peak_bytes=%d solve_ms=%.3f",
        profile.edges,profile.merges,profile.largest,profile.limits,scratch.peak_memory_allocated,
        time.duration_milliseconds(profile.solve))
    fmt.printf(" returned_paths=%d return_projections=%d",profile.returns,profile.projections)
    fmt.printf(" model_reads=%d model_writes=%d",profile.model_reads,profile.model_writes)
    for n,reason in reasons { if reason!=.None { fmt.printf(" reason_%v=%d",reason,n) } }
    fmt.println()
    if !details { return }
    for p in ordered {
        d:=p.key.entry
        fmt.printf("%s:%d:%d %s.%s[%d] %s %v\n",snapshot_path(c.root,p.binding.file),p.binding.line,p.binding.column,
            d.package_name,d.name,p.key.position,d.file.src[p.binding.offset:p.binding.end_offset],p.effect)
        if p.indirect.use!=0 { fmt.printf("  indirect_hops=%d\n",p.indirect.distance) }
        if p.proof[.Unknown].use!=0 { fmt.printf("  unknown_hops=%d\n",p.proof[.Unknown].distance) }
        for &u in p.uses {
            loc:=e.location(u.token)
            fmt.printf("  %d:%d %v",loc.line,loc.column,u.kind)
            for step in u.path {
                switch step.kind {
                case .Field: fmt.printf(".%s",step.field.field)
                case .Dereference: fmt.print("^")
                case .Element: fmt.print("[]")
                case .Slice: fmt.print("[:]")
                }
            }
            if u.via_alias { fmt.print(" via_alias") }
            if u.result!=0 { fmt.printf(" result=%d",u.result-1) }
            if callee,via:=e.state_return_source(&idx,p,&u); via!=nil {
                entry:=callee.key.entry
                fmt.printf(" from=%s.%s[%d]",entry.package_name,entry.name,via.result-1)
            }
            if u.call!=0 {
                call:=idx.calls[u.call-1]
                callee:=idx.parameters[call.callee].key
                at:=e.location(call.expr)
                fmt.printf(" call=%s.%s[%d]@%d:%d",callee.entry.package_name,callee.entry.name,callee.position,at.line,at.column)
            }
            if u.reason!=.None { fmt.printf(" unknown=%v",u.reason) }
            if u.conditional { fmt.print(" conditional") }
            if u.deferred { fmt.print(" deferred") }
            if u.model!=.None { fmt.printf(" model=%s.%s",e.state_model_package(u.model),e.source_slice(d.file,u.token)) }
            fmt.println()
        }
    }
}
parameter_trace :: proc(c:^e.Catalog,name:string) {
    idx:=e.build_state_index(c)
    review:=e.state_project_contracts(&idx)
    if review.problem!="" { fmt.eprintln(review.problem); os.exit(1) }
    found:=false
    for &p in idx.parameters {
        d:=p.key.entry
        if fmt.tprintf("%s.%s[%d]",d.package_name,d.name,p.key.position)!=name { continue }
        found=true
        fmt.printf("%s %v\n",name,p.effect)
        if check,saved:=e.state_review_input(&review,&p); check!=nil {
            fmt.printf("Read-only contract %v at %s:%d\n",check.status,snapshot_path(c.root,check.source.file),check.source.line)
            if saved { fmt.println("Expected read-only in .odviser/readonly.json") }
        }
        for effect in ([3]e.State_Parameter_Effect{.Direct,.Indirect,.Unknown}) {
            trace:=e.state_parameter_explain(&idx,p.key,effect)
            if trace.status!=.Ready { continue }
            print_explanation(&idx,effect,trace)
        }
    }
    if !found { fmt.eprintln("Parameter not found:",name); os.exit(2) }
}

print_explanation :: proc(idx:^e.State_Index,effect:e.State_Parameter_Effect,trace:e.State_Parameter_Explanation) {
    c:=idx.catalog
    fmt.printf("%v hops=%d path=",effect,len(trace.hops)-1)
    for step in trace.path {
        switch step.kind {
        case .Field: fmt.printf(".%s",step.field.field)
        case .Dereference: fmt.print("^")
        case .Element: fmt.print("[]")
        case .Slice: fmt.print("[:]")
        }
    }
    if trace.path_limited { fmt.print("…") }
    fmt.println()
    for h in trace.hops {
        key:=h.parameter.key
        if callee,via:=e.state_return_source(idx,h.parameter,h.use); via!=nil {
            at:=e.location(via.token)
            d:=callee.key.entry
            fmt.printf("  %s:%d:%d %s.%s[%d] Return result=%d\n",
                snapshot_path(c.root,at.file),at.line,at.column,d.package_name,d.name,callee.key.position,via.result-1)
        }
        loc:=e.location(h.call) if h.call!=nil else e.location(h.use.token)
        fmt.printf("  %s:%d:%d %s.%s[%d] ",snapshot_path(c.root,loc.file),loc.line,loc.column,
            key.entry.package_name,key.entry.name,key.position)
        if h.call!=nil { fmt.print("Call") }
        else if h.use.reason!=.None { fmt.printf("unknown=%v",h.use.reason) }
        else { fmt.print(h.use.kind) }
        if h.use.via_alias { fmt.print(" via_alias") }
        if h.use.conditional { fmt.print(" conditional") }
        if h.use.deferred { fmt.print(" deferred") }
        if h.use.model!=.None { fmt.printf(" model=%s.%s",e.state_model_package(h.use.model),e.source_slice(key.entry.file,h.use.token)) }
        fmt.println()
    }
}

print_field_examples :: proc(idx:^e.State_Index,target:e.State_Target) {
    found:=e.state_field_examples(idx,target)
    if found.status!=.Ready { fmt.eprintln("Field unavailable",found.status); os.exit(2) }
    fmt.printf("examples=%d inputs=%d limited=%t\n",len(found.examples),found.inputs,found.limited)
    for example in found.examples {
        print_explanation(idx,.Indirect,e.state_field_explain(idx,example))
    }
}

// Check the published conclusions without running the propagation solver
// again. Cross-check direct sites, local evidence and each outgoing edge.
// This catches contradictory evidence, not omissions in the syntax walk.
audit_read_only :: proc(idx:^e.State_Index) {
    if !idx.ready { fmt.eprintln("State index unavailable"); os.exit(2) }
    inputs,unused,uses,calls,local,failures:=0,0,0,0,0,0
    for &p in idx.parameters {
        if p.effect!=.Read_Only { continue }
        inputs+=1
        if len(p.uses)==0 { unused+=1 }
        problem:=""
        if p.direct!=0 || p.indirect.use!=0 { problem="mutation witness" }
        for proof in p.proof { if proof.use!=0 { problem="write or unresolved proof" } }
        for id in idx.by_entry[p.key.entry] {
            s:=&idx.sites[id]
            if s.root==.Parameter && s.root_offset==p.binding.offset && (s.kind==.Write || s.kind==.Read_Write) {
                problem="direct store in the site index"
            }
        }
        for u in p.uses {
            uses+=1
            if u.reason!=.None || u.kind==.Write || u.kind==.Read_Write { problem="write or unresolved use" }
            if u.call==0 { continue }
            calls+=1
            callee:=&idx.parameters[idx.calls[u.call-1].callee]
            if callee.effect==.Read_Only { continue }
            // Only a write confined to a local copy can be discarded.
            if u.projection==.Local && callee.proof[.Slot].use!=0 &&
               callee.proof[.Shared].use==0 && callee.proof[.Unknown].use==0 {
                local+=1
            } else { problem="unaccounted callee effect" }
        }
        if problem!="" {
            failures+=1
            fmt.eprintf("%s:%d %s[%d] %s\n",p.binding.file,p.binding.line,p.key.entry.name,p.key.position,problem)
        }
    }
    fmt.printf("read_only=%d unused=%d uses=%d calls=%d local_copies=%d contradictions=%d\n",
        inputs,unused,uses,calls,local,failures)
    if failures!=0 { os.exit(1) }
}
