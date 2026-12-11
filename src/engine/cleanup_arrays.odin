package engine

import "core:slice"
import ast "core:odin/ast"

cleanup_backing_id :: proc(r:^Cleanup_Reader,v:Cleanup_Value) -> int {
    v:=v
    if v.descriptor_slot!=0 { v=r.values[v.descriptor_slot].value }
    if v.dynamic_array && !v.pointer { return container_backing(r.b.index,v.id) }
    return v.backing
}
cleanup_backing_access :: proc(r:^Cleanup_Reader,x:^ast.Expr,v:Cleanup_Value) {
    idx:=r.b.index; id:=cleanup_backing_id(r,v); borrow:=v.backing_borrow
    if borrow==0 && (v.id in idx.borrow_calls || idx.borrow_formals[v.id]) {
        append(&idx.backing_borrows,Borrow_Link{storage=v.id})
        borrow=len(idx.backing_borrows)
    }
    access:=v.binding if v.binding!=0 else -v.id
    observe:=access!=0 && (borrow!=0 || v.id in r.b.allocated_values)
    site:Cleanup_Site
    if id!=0 {
        cleanup_record_read(r,x,Cleanup_Value{id=id,binding=v.binding},0,false,.Backing)
        site=idx.reads[len(idx.reads)-1].site
    } else if borrow!=0 || observe {
        site=cleanup_site(r,x,source_slice(r.b.catalog.entries[r.entry].file,x))
        site.binding=v.binding
    }
    if borrow!=0 { append(&idx.borrow_uses,Borrow_Observation{borrow,site}) }
    if observe { append(&idx.reference_accesses,Invalidation_Access{access,site}) }
}

cleanup_descriptor_input :: proc(b:^Cleanup_Builder,param:int) -> int {
    if id,ok:=b.descriptor_inputs[param]; ok { return id }
    id:=cleanup_id(b.index); b.descriptor_inputs[param]=id
    return id
}

// The address of a descriptor and the backing observed through that address
// are separate even for a field or incoming pointer with no known caller.
cleanup_bind_descriptor :: proc(r:^Cleanup_Reader,v:^Cleanup_Value) {
    if !v.dynamic_array || !v.pointer || v.id==0 || v.descriptor_slot!=0 { return }
    slot:=cleanup_descriptor_input(r.b,v.id)
    if slot not_in r.values {
        content:=v^; content.id=slot; content.pointer=false
        r.values[slot]={value=content}
    }
    v.descriptor_slot=slot
}

cleanup_argument_value :: proc(r:^Cleanup_Reader,call:int,v:Cleanup_Value,synchronous:=false) -> int {
    if slot:=v.descriptor_slot; slot!=0 {
        key:=[2]int{call,v.id}
        if key in r.b.descriptor_args { return v.id }
        binding:=r.values[slot]
        r.b.descriptor_args[key]=binding.value.id
        if synchronous {
            // A synchronous callee can replace this descriptor. Saved array
            // copies and slices continue to refer to the pre-call backing.
            after:=cleanup_id(r.b.index)
            if field,ok:=r.b.descriptor_fields[slot]; ok {
                // The post-call version already includes the old backing on
                // paths where the callee leaves the descriptor untouched.
                field_out:=cleanup_field_node(r,field.base,field.record,field.name,true,true)
                cleanup_link(r.b.index,after,field_out)
            }
            r.b.descriptor_calls[key]={before=binding.value.id,after=after}
            if binding.value.empty { r.b.zero_arrays[binding.value.id]=true }
            r.b.post_call_arrays[after]=true
            binding.value.id=after; binding.value.empty=false; r.values[slot]=binding
        }
    }
    return v.id
}

cleanup_descriptor_output :: proc(b:^Cleanup_Builder,call,address,out:int) -> int {
    invocation:=&b.descriptor_calls[[2]int{call,address}]
    invocation.outputs.allocator=b.work
    if !slice.contains(invocation.outputs[:],out) {
        append(&invocation.outputs,out)
    }
    return invocation.after
}

cleanup_finish_descriptor_calls :: proc(b:^Cleanup_Builder) {
    idx:=b.index
    memo:=make(map[Cleanup_Predicate]Cleanup_Predicate,b.scratch)
    cleared:=make([dynamic]int,b.scratch)
    unknown_target:=make(map[int]bool,b.scratch)
    for call in idx.indirect {
        if call.mode==.Call && (call.possible_external || len(idx.call_targets[call.call])==0 || idx.points_limited) { unknown_target[call.call]=true }
    }
    // The map groups writes by invocation, but its iteration order must
    // not choose the order of graph edges or predicate construction.
    keys:=make([dynamic][2]int,0,len(b.descriptor_calls),b.scratch)
    for key in b.descriptor_calls { append(&keys,key) }
    slice.sort_by(keys[:],proc(a,b:[2]int)->bool {
        return a[0]<b[0] if a[0]!=b[0] else a[1]<b[1]
    })
    for key in keys {
        inv:=b.descriptor_calls[key]
        call:=key[0]
        written:=GUARD_FALSE
        all_zero:=len(inv.outputs)>0
        for out in inv.outputs {
            if guard,ok:=b.descriptor_writes[out]; ok {
                clear(&memo)
                written=cleanup_or(&idx.conditions,written,cleanup_substitute_guard(b,guard,call,&memo))
            }
            writes:=cleanup_edges(idx.backward,out)
            for arc in writes.arcs { edge:=cleanup_bound(writes,arc); if !b.zero_arrays[edge.to] { all_zero=false } }
        }
        if unknown_target[call] || len(idx.call_targets[call])>1 && written!=GUARD_FALSE { written=GUARD_UNKNOWN }
        if written==GUARD_TRUE {
            if all_zero { append(&cleared,inv.after) }
            continue
        }
        cleanup_link(idx,inv.before,inv.after)
        if written==GUARD_FALSE { b.descriptor_unchanged[inv.after]=inv.before }
        else {
            // Callee writes reach the new version via its output. It can
            // still be the incoming backing on a path that skips the write.
            idx.backing_choices[inv.after]={{inv.before,0},{-written,written}}
        }
    }
    for id in cleared { b.zero_arrays[id]=true }
    // An append through a descriptor cleared by the callee is the first
    // allocation of its new backing. Other appends retain their input flow.
    for growth in b.descriptor_growth {
        before:=growth.before
        for next,ok:=b.descriptor_unchanged[before]; ok; next,ok=b.descriptor_unchanged[before] { before=next }
        if b.zero_arrays[before] { append(&idx.allocations,growth.allocation) }
        else {
            cleanup_link(idx,growth.before,growth.allocation.value)
            b.descriptor_unchanged[growth.allocation.value]=before
        }
    }
    // A nested loop can prove an enclosing back edge unchanged. Visit
    // inner headers first and revisit a pending equality whenever one of
    // its unresolved endpoints becomes an alias. No speculative unions.
    pending:=make([dynamic]int,b.scratch)
    waiting:=make(map[int][dynamic]int,b.scratch)
    registered:=make(map[[2]int]bool,b.scratch)
    for phi in idx.loop_headers { append(&pending,phi) }
    slice.sort(pending[:])
    for len(pending)>0 {
        phi:=pop(&pending)
        if phi in b.descriptor_unchanged { continue }
        inputs:=idx.loop_headers[phi]
        incoming,back:=inputs[0],inputs[1]
        if incoming==0 || back==0 { continue }
        for (incoming in b.descriptor_unchanged) { incoming=b.descriptor_unchanged[incoming] }
        for (back in b.descriptor_unchanged) { back=b.descriptor_unchanged[back] }
        if incoming==phi { continue }
        if back==phi || back==incoming {
            b.descriptor_unchanged[phi]=incoming
            dependents:=waiting[phi]
            append(&pending,..dependents[:])
        } else {
            for endpoint in ([2]int{incoming,back}) {
                if endpoint not_in idx.loop_headers || registered[{endpoint,phi}] { continue }
                registered[{endpoint,phi}]=true
                ids:=waiting[endpoint]
                ids.allocator=b.scratch
                append(&ids,phi)
                waiting[endpoint]=ids
            }
        }
    }
    for after,&before in b.descriptor_unchanged {
        for next,ok:=b.descriptor_unchanged[before]; ok; next,ok=b.descriptor_unchanged[before] { before=next }
        idx.field_origin[after]=idx.field_origin[before] if before in idx.field_origin else before
        if b.zero_arrays[before] { b.zero_arrays[after]=true }
    }
    for _,&choice in idx.loop_choices { for &v in choice.value { if before,ok:=b.descriptor_unchanged[v]; ok { v=before } } }
    kept:=0
    for release in idx.releases {
        if idx.array_deletes[release.site.source] && b.zero_arrays[release.value] { continue }
        idx.releases[kept]=release; kept+=1
    }
    resize(&idx.releases,kept)
}

// Keep the conditions that select an alias. Choosing a pointer to a live
// element on one arm must not imply a definite stale access on both arms.
cleanup_join_backing :: proc(r:^Cleanup_Reader,v:^Cleanup_Value,left:^Cleanup_Reader,a:Cleanup_Value,right:^Cleanup_Reader,b:Cleanup_Value,guards:[2]Cleanup_Predicate) {
    if !a.dynamic_array && !b.dynamic_array && a.backing==0 && b.backing==0 { return }
    // Empty dynamic descriptors can carry different allocators despite
    // having identical (nil) backing pointers. Keep both guarded origins.
    if a.empty && b.empty && a.dynamic_array && b.dynamic_array {
        v.empty=true
        v.growth_allocator=a.growth_allocator
        if a.growth_allocator!=b.growth_allocator {
            v.growth_allocator=cleanup_id(r.b.index)
            for arm,i in ([2]^Cleanup_Reader{left,right}) {
                source:=a if i==0 else b
                arena:=source.growth_allocator if source.growth_allocator!=0 else arm.ambient
                cleanup_link(r.b.index,arena,v.growth_allocator,path=arm.path,evidence=memory_guard_evidence(arm,source.binding,guards[i]))
            }
        }
    }
    old:=[2]int{cleanup_backing_id(left,a),cleanup_backing_id(right,b)}
    merged:=old[0]
    if old[0]!=old[1] {
        if old==([2]int{a.id,b.id}) { merged=v.id }
        else { merged=cleanup_field_merge(r.b.index,old[0],old[1]) }
        alternatives:=guards
        if alternatives[0]==alternatives[1] { alternatives={GUARD_UNKNOWN,GUARD_UNKNOWN} }
        r.b.index.backing_choices[merged]={old,alternatives}
    }
    if a.descriptor_slot!=b.descriptor_slot {
        slot:=cleanup_id(r.b.index)
        content:=a if a.descriptor_slot==0 else left.values[a.descriptor_slot].value
        content.id=merged; content.pointer=false; content.descriptor_slot=0
        r.values[slot]={value=content}; v.descriptor_slot=slot
    } else if a.backing!=0 || b.backing!=0 { v.backing=merged }
}
