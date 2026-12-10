package engine

import "core:slice"
import "core:strings"
import ast "core:odin/ast"

// A descriptor version names its backing and the entries visible at this
// observation. Mutating an entry creates a new version. Earlier reads and
// values returned by a removal keep their original flow edges.
Container_Key :: struct { number:int, integer:bool }
Container_Cell :: struct { lookup:Container_Key, key,value:int, present:Cleanup_Predicate, static_key,static_value:int }
Container_State :: struct {
    spare:int, // bytes outside the current length, observable only via non-zero growth
    storage,rest:int, // rest is a previous version with unknown entries
    cells:[dynamic]Container_Cell,
    excluded:[]Container_Key, // keys already removed or replaced in the unindexed remainder
    length,capacity:Loop_Integer,
}
// Copies of the descriptor see a write into their common existing backing.
// Length/capacity mutations only change the descriptor passed to the builtin.
Container_Address :: struct { slot,storage:int, key:Cleanup_Value, expr:^ast.Expr }
Container_Source :: struct { value:int, guard:Cleanup_Predicate }
CONTAINER_CELL_LIMIT :: 32

// Conditions on container membership may include every preceding iteration.
// Keep small equality/branch decisions exact. For large conjunctions an
// unknown operand retains the necessary smaller condition.
container_and :: proc(r:^Cleanup_Reader,a,b:Cleanup_Predicate)->Cleanup_Predicate {
    c:=&r.b.index.conditions
    if a== -b && a!=GUARD_UNKNOWN { return GUARD_FALSE }
    if a==b || a==GUARD_TRUE || b==GUARD_TRUE || a==GUARD_FALSE || b==GUARD_FALSE { return cleanup_and(c,a,b) }
    size_a,size_b:=0,0
    if abs(a)>1 { size_a=int(c.sizes[int(abs(a))-2]) }
    if abs(b)>1 { size_b=int(c.sizes[int(abs(b))-2]) }
    if max(size_a,size_b)>32 {
        r.b.index.summarized_containers[r.entry]=true
        return cleanup_and(c,GUARD_UNKNOWN,a if size_a<size_b else b)
    }
    return cleanup_and(c,a,b)
}

container_key :: proc(v:Cleanup_Value)->Container_Key {
    if v.integer.known { return {v.integer.value,true} }
    return {v.key_source if v.key_source!=0 else v.id,false}
}
container_equal :: proc(r:^Cleanup_Reader,a,b:Container_Key)->Cleanup_Predicate {
    if a.integer && b.integer { return GUARD_TRUE if a.number==b.number else GUARD_FALSE }
    if a==b && a.number!=0 { return GUARD_TRUE }
    if !a.integer && !b.integer && a.number<0 && b.number<0 { return GUARD_FALSE }
    if a=={} || b=={} { return GUARD_UNKNOWN }
    pair:=[2]Container_Key{a,b}
    if a.number>b.number || a.number==b.number && a.integer { pair={b,a} }
    if test,ok:=r.b.key_tests[pair]; ok { return test }
    test:=cleanup_decision(&r.b.index.conditions,cleanup_id(r.b.index),GUARD_FALSE,GUARD_TRUE)
    r.b.key_tests[pair]=test
    return test
}
container_backing :: proc(idx:^Cleanup_Index,id:int)->int {
    if backing,ok:=idx.container_storage[id]; ok { return backing }
    return id
}
container_state :: proc(r:^Cleanup_Reader,v:Cleanup_Value)->Container_State {
    if s,ok:=r.b.container_states[v.id]; ok { return s }
    if v.empty { return {storage=v.id,length={0,true},capacity={0,true}} }
    return {storage=v.id,rest=v.id}
}
container_borrow :: proc(r:^Cleanup_Reader,n:^ast.Node,v:^Cleanup_Value,container:Cleanup_Value) {
    borrow_from(r,n,v,container,borrow_storage(r,container))
}
// An allocator may resize in place. A possible move only affects addresses
// into the old backing; copying a stored pointer out keeps its pointee alive.
container_move :: proc(r:^Cleanup_Reader,n:^ast.Node,storage:int,success:Cleanup_Predicate) {
    if storage==0 || success==GUARD_FALSE { return }
    site:=cleanup_site(r,n,source_slice(r.b.catalog.entries[r.entry].file,n))
    site.guard=container_and(r,site.guard,success)
    invalidation_snapshot(r,site)
    list:=r.b.index.backing_moves[storage]; append(&list,site); r.b.index.backing_moves[storage]=list
}
// Robin Hood insertion and backward-shift deletion may overwrite a saved
// map slot even when the table stays at the same capacity.
container_change_slots :: proc(r:^Cleanup_Reader,n:^ast.Node,s:Container_State,guard:Cleanup_Predicate,removed:bool) {
    if guard==GUARD_FALSE || len(s.cells)==0 && s.rest==0 { return }
    site:=cleanup_site(r,n,source_slice(r.b.catalog.entries[r.entry].file,n))
    site.guard=container_and(r,site.guard,guard)
    changes:=r.b.index.map_slot_changes[s.storage]
    append(&changes,Memory_Evidence_Step{.Container_Remove if removed else .Container_Store,site,0})
    r.b.index.map_slot_changes[s.storage]=changes
}
container_removed :: proc(r:^Cleanup_Reader,n:^ast.Node,id:int,guard:Cleanup_Predicate) {
    if id==0 || guard==GUARD_FALSE { return }
    site:=cleanup_site(r,n,source_slice(r.b.catalog.entries[r.entry].file,n))
    site.guard=container_and(r,site.guard,guard)
    append(&r.b.index.container_removals,Cleanup_Access{site=site,value=id})
}
container_contents_union :: proc(idx:^Cleanup_Index,a,b:int)->int {
    if a==0 || a==b { return b }
    if b==0 { return a }
    id:=cleanup_id(idx)
    cleanup_link(idx,a,id,kind=.Contents); cleanup_link(idx,b,id,kind=.Contents)
    return id
}
container_new :: proc(r:^Cleanup_Reader,v:Cleanup_Value,length,capacity:Loop_Integer) {
    r.b.container_states[v.id]={storage=v.id,length=length,capacity=capacity}
}
container_add :: proc(r:^Cleanup_Reader,s:^Container_State,cell:Container_Cell) {
    if cell.present==GUARD_FALSE || cell.key==0 && cell.value==0 && !cell.lookup.integer && cell.lookup.number==0 { return }
    for &old in s.cells {
        if old.lookup==cell.lookup && old.key==cell.key && old.value==cell.value {
            if old.static_key!=cell.static_key { old.static_key=0 }
            if old.static_value!=cell.static_value { old.static_value=0 }
            old.present=cleanup_or(&r.b.index.conditions,old.present,cell.present)
            return
        }
    }
    if s.cells.allocator.procedure==nil { s.cells.allocator=r.b.work }
    append(&s.cells,cell)
}
// Retain the guard on the value itself for consumers in other procedures.
// The release query can also combine complementary alternatives at a local read.
container_guarded :: proc(r:^Cleanup_Reader,value:int,guard:Cleanup_Predicate)->int {
    if value==0 || guard==GUARD_FALSE { return 0 }
    if guard==GUARD_TRUE { return value }
    idx:=r.b.index; gate:=cleanup_id(idx)
    cleanup_link(idx,value,gate,evidence=memory_guard_evidence(r,0,guard))
    idx.uncertain_receiver[gate]=true
    idx.loop_choices[gate]={{value,0},{guard,-guard}}
    return gate
}
container_publish :: proc(r:^Cleanup_Reader,v:Cleanup_Value,s:Container_State)->Cleanup_Value {
    idx:=r.b.index; out:=v; out.id=cleanup_id(idx)
    cleanup_link(idx,s.storage,out.id,kind=.Backing)
    idx.container_storage[out.id]=s.storage
    if s.rest!=0 {
        cleanup_link(idx,s.rest,out.id,kind=.Contents)
    }
    for cell in s.cells {
        cleanup_link(idx,container_guarded(r,cell.key,cell.present),out.id,kind=.Contains_Key)
        cleanup_link(idx,container_guarded(r,cell.value,cell.present),out.id,kind=.Contains)
    }
    if len(s.cells)>CONTAINER_CELL_LIMIT {
        idx.summarized_containers[r.entry]=true
        r.b.container_states[out.id]={storage=s.storage,spare=s.spare,rest=out.id,length=s.length,capacity=s.capacity}
    } else { r.b.container_states[out.id]=s }
    return out
}
// A join combines membership under the original branch guards. Both paths
// can mutate one backing without creating two backing allocations.
container_join :: proc(r:^Cleanup_Reader,out:int,a,b:Cleanup_Value,guards:[2]Cleanup_Predicate) {
    if a.id not_in r.b.container_states && b.id not_in r.b.container_states { return }
    left,right:=container_state(r,a),container_state(r,b)
    idx:=r.b.index; merged:=Container_State{storage=out}
    if left.storage==right.storage { merged.storage=left.storage; idx.container_storage[out]=left.storage }
    merged.spare=container_contents_union(idx,left.spare,right.spare)
    if left.length==right.length { merged.length=left.length }
    if left.capacity==right.capacity { merged.capacity=left.capacity }
    for side,i in ([2]Container_State{left,right}) {
        if side.rest!=0 {
            if merged.rest==0 { merged.rest=cleanup_id(idx) }
            cleanup_link(idx,container_guarded(r,side.rest,guards[i]),merged.rest,kind=.Contents)
        }
        for cell in side.cells {
            item:=cell; item.present=container_and(r,cell.present,guards[i])
            container_add(r,&merged,item)
        }
    }
    if len(merged.cells)>CONTAINER_CELL_LIMIT { idx.summarized_containers[r.entry]=true; merged.rest=out; merged.cells={} }
    r.b.container_states[out]=merged
}
container_write :: proc(r:^Cleanup_Reader,x:^ast.Expr,slot:int,v:Cleanup_Value,s:Container_State)->Cleanup_Value {
    out:=container_publish(r,v,s)
    if slot!=0 {
        binding:=r.values[slot]; binding.value=out; r.values[slot]=binding
        if dest:=cleanup_field_write(r,x,true); dest!=0 { cleanup_link(r.b.index,out.id,dest) }
        else if binding.persistent { cleanup_link(r.b.index,out.id,slot) }
    }
    return out
}
container_share_write :: proc(r:^Cleanup_Reader,slot:int,before,after:Cleanup_Value) {
    if slot==0 { return }
    for other,&binding in r.values {
        v:=binding.value
        if other==slot || v.pointer || v.descriptor_slot!=0 || v.container_slot!=0 || v.backing!=0 { continue }
        if (v.is_map || v.dynamic_array) && v.id==before.id { binding.value.id=after.id }
    }
}
container_stored :: proc(r:^Cleanup_Reader,n:^ast.Node,label:string,v:Cleanup_Value)->int {
    if v.id==0 { return 0 }
    item:=cleanup_record_copy(r,v,carry_contents=true)
    id:=cleanup_id(r.b.index)
    event:=memory_record_evidence(r,n,.Container_Store,label,v.binding)
    cleanup_link(r.b.index,item.id,id,evidence=event)
    r.b.container_inputs[id]={v.id,v.backing_borrow,v.static_storage,r.b.index.evidence[event-1].site}
    return id
}
container_owner_store :: proc(r:^Cleanup_Reader,n:^ast.Node,label:string,slot,value:int,guard:Cleanup_Predicate) {
    if value==0 || slot==0 || guard==GUARD_FALSE { return }
    site:=cleanup_site(r,n,label)
    site.guard=container_and(r,site.guard,guard)
    append(&r.b.index.stores,Cleanup_Access{site,container_guarded(r,value,guard),slot,false,0,.Value})
}
container_pick :: proc(r:^Cleanup_Reader,dest:int,sources:[]Container_Source,event:int) {
    idx:=r.b.index
    // A replacement can leave the same value at this lookup on both
    // equality branches. Combine its support before building the witness.
    support:=make([dynamic]Container_Source,r.b.scratch)
    for s in sources {
        if s.value==0 || s.guard==GUARD_FALSE { continue }
        present:=false
        for &prior in support {
            if prior.value==s.value {
                prior.guard=cleanup_or(&idx.conditions,prior.guard,s.guard)
                present=true; break
            }
        }
        if !present { append(&support,s) }
    }
    for s in support { cleanup_link(idx,container_guarded(r,s.value,s.guard),dest,evidence=event) }
    if len(support)>0 { idx.container_sources[dest]=slice.clone(support[:]) }
}
Container_Presence :: struct { rest:int, key:Container_Key }
container_presence :: proc(r:^Cleanup_Reader,v:Cleanup_Value,key:Container_Key)->Cleanup_Predicate {
    s:=container_state(r,v); c:=&r.b.index.conditions
    found:=GUARD_FALSE
    if s.rest!=0 {
        id:=Container_Presence{s.rest,key}
        predicate,known:=r.b.map_presence[id]
        if !known { predicate=cleanup_decision(c,cleanup_id(r.b.index),GUARD_FALSE,GUARD_TRUE); r.b.map_presence[id]=predicate }
        found=container_and(r,predicate,container_rest_match(r,s,key))
    }
    for cell in s.cells {
        found=cleanup_or(c,found,container_and(r,cell.present,container_equal(r,cell.lookup,key)))
    }
    return found
}

container_rest_match :: proc(r:^Cleanup_Reader,s:Container_State,lookup:Container_Key)->Cleanup_Predicate {
    if s.rest==0 { return GUARD_FALSE }
    match:=GUARD_TRUE
    for known in s.excluded { match=container_and(r,match,-container_equal(r,lookup,known)) }
    return match
}
container_sources :: proc(r:^Cleanup_Reader,s:Container_State,lookup:Container_Key,key,all:bool)->[]Container_Source {
    list:=make([dynamic]Container_Source,r.b.scratch)
    if s.rest!=0 {
        fallback:=cleanup_id(r.b.index)
        cleanup_link(r.b.index,s.rest,fallback,kind=.Extract_Key if key else .Extract)
        guard:=GUARD_UNKNOWN
        if !all { guard=container_and(r,guard,container_rest_match(r,s,lookup)) }
        append(&list,Container_Source{fallback,guard})
    }
    for cell in s.cells {
        guard:=cell.present
        if !all { guard=container_and(r,guard,container_equal(r,cell.lookup,lookup)) }
        if guard!=GUARD_FALSE { append(&list,Container_Source{cell.key if key else cell.value,guard}) }
    }
    return list[:]
}
// Overwrite, insert and erase share one equality decision. A replacement
// retains the stored key object even when a different allocation compares equal.
container_map_edit :: proc(r:^Cleanup_Reader,n:^ast.Node,x:^ast.Expr,label:string,slot:int,v,k,val:Cleanup_Value,erase:bool)->(out:Cleanup_Value,found:Cleanup_Predicate) {
    idx:=r.b.index
    s:=container_state(r,v); next:=s; next.cells={}
    lookup:=container_key(k)
    remaining:=GUARD_TRUE
    item:=0 if erase else container_stored(r,n,label,val)
    persistent:=v.shared || r.values[slot].persistent
    for cell in s.cells {
        hit:=container_and(r,remaining,container_and(r,cell.present,container_equal(r,lookup,cell.lookup)))
        kept:=cell; kept.present=container_and(r,cell.present,-hit)
        container_add(r,&next,kept)
        container_removed(r,n,cell.value,hit)
        if erase { container_removed(r,n,cell.key,hit) }
        if !erase && hit!=GUARD_FALSE { container_add(r,&next,{cell.lookup,cell.key,item,hit,cell.static_key,val.static_storage}) }
        remaining=container_and(r,remaining,-hit)
    }
    if s.rest!=0 {
        // The unindexed part of an incoming or widened map may already own
        // this key. Keep the supplied key conditional on a fresh insertion.
        present,known:=r.b.map_presence[Container_Presence{s.rest,lookup}]
        if !known { present=GUARD_UNKNOWN }
        else if cleanup_and(&idx.conditions,r.guard,present)==GUARD_FALSE { present=GUARD_FALSE }
        else if cleanup_and(&idx.conditions,r.guard,-present)==GUARD_FALSE { present=GUARD_TRUE }
        matched:=container_and(r,present,container_rest_match(r,s,lookup))
        hit:=container_and(r,remaining,matched)
        if !erase && hit!=GUARD_FALSE {
            old:=cleanup_id(idx); cleanup_link(idx,s.rest,old,kind=.Extract_Key)
            container_add(r,&next,{lookup,old,item,hit,0,val.static_storage})
        }
        remaining=container_and(r,remaining,-matched)
        if !slice.contains(s.excluded,lookup) && lookup!={} {
            if len(s.excluded)<CONTAINER_CELL_LIMIT {
                next.excluded=make([]Container_Key,len(s.excluded)+1,r.b.work)
                copy(next.excluded,s.excluded); next.excluded[len(s.excluded)]=lookup
            } else { idx.summarized_containers[r.entry]=true }
        }
    }
    if !erase {
        if remaining!=GUARD_FALSE {
            stored:=container_stored(r,n,label,k)
            container_add(r,&next,{lookup,stored,item,remaining,k.static_storage,val.static_storage})
            memory_note_container_write(r,n,slot,label,k,.Key,remaining)
            if persistent { container_owner_store(r,n,label,slot,stored,remaining) }
        }
        memory_note_container_write(r,n,slot,label,val,.Value,GUARD_TRUE)
        if persistent { container_owner_store(r,n,label,slot,item,GUARD_TRUE) }
    }
    container_change_slots(r,n,s,-remaining if erase else remaining,erase)
    out=container_write(r,x,slot,v,next)
    if !erase && remaining==GUARD_FALSE { container_share_write(r,slot,v,out) }
    return out,-remaining
}

container_array_set :: proc(r:^Cleanup_Reader,n:^ast.Node,x:^ast.Expr,label:string,slot:int,v,k,val:Cleanup_Value)->Cleanup_Value {
    s:=container_state(r,v); next:=s; next.cells={}
    lookup:=container_key(k); item:=container_stored(r,n,label,val)
    for cell in s.cells {
        old:=cell
        hit:=container_equal(r,lookup,cell.lookup)
        container_removed(r,n,cell.value,container_and(r,cell.present,hit))
        old.present=container_and(r,old.present,-hit)
        container_add(r,&next,old)
    }
    container_add(r,&next,{lookup,0,item,GUARD_TRUE,0,val.static_storage})
    memory_note_container_write(r,n,slot,label,val,.Element,GUARD_TRUE)
    if v.shared || r.values[slot].persistent { container_owner_store(r,n,label,slot,item,GUARD_TRUE) }
    out:=container_write(r,x,slot,v,next)
    container_share_write(r,slot,v,out)
    return out
}
container_slice :: proc(r:^Cleanup_Reader,v:Cleanup_Value,lo,hi:Loop_Integer)->Cleanup_Value {
    s,known:=r.b.container_states[v.id]
    if !known { return v }
    next:=s; next.cells={}; next.length={}; next.capacity={}
    if lo.known && hi.known { next.length={max(0,hi.value-lo.value),true} }
    for cell in s.cells {
        entry:=cell
        if cell.lookup.integer {
            if lo.known && cell.lookup.number<lo.value || hi.known && cell.lookup.number>=hi.value { continue }
            if lo.known { entry.lookup.number-=lo.value } else { entry.lookup={} }
        }
        if !lo.known || !hi.known || !cell.lookup.integer { entry.present=container_and(r,entry.present,GUARD_UNKNOWN) }
        container_add(r,&next,entry)
    }
    return container_publish(r,v,next)
}

// The builtin procedure group and its dynamic-array/map overload have the
// same effects. User procedures remain resolved by their project identity.
container_builtin_name :: proc(name:string)->string {
    builtin:=strings.trim_prefix(name,"base:runtime.")
    op:=strings.trim_suffix(builtin,"_dynamic_array")
    switch op {
    case "clear_map": return "clear"
    case "shrink_map": return "shrink"
    case "reserve_map": return "reserve"
    case "map_insert","map_upsert","delete_key": return op
    }
    return op if container_array_op(op) else name
}
container_array_op :: proc(name:string)->bool {
    switch name {
    case "clear","resize","non_zero_resize","shrink","reserve","non_zero_reserve",
         "ordered_remove","unordered_remove","remove_range",
         "pop","pop_safe","pop_front","pop_front_safe",
         "append","append_elem","append_elems","non_zero_append": return true
    }
    return false
}
container_operand :: proc(r:^Cleanup_Reader,expr:^ast.Expr,actual:Cleanup_Value)->(^ast.Expr,int,Cleanup_Value) {
    x:=ast.unparen_expr(memory_argument(expr))
    if u,ok:=x.derived.(^ast.Unary_Expr); ok && u.op.text=="&" { x=ast.unparen_expr(u.expr) }
    slot,v:=cleanup_lvalue(r,x)
    if actual.container_slot!=0 { slot=actual.container_slot; v=r.values[slot].value }
    if v.descriptor_slot!=0 { slot=v.descriptor_slot; v=r.values[slot].value }
    if v.id==0 { v=actual }
    return x,slot,v
}
container_array_call :: proc(r:^Cleanup_Reader,n:^ast.Call_Expr,name:string,args,additional:[]Cleanup_Value)->(Cleanup_Value,bool) {
    if len(args)==0 { return {},false }
    pos:=cleanup_argument_index(n.args,"array",0)
    if pos<0 { pos=cleanup_argument_index(n.args,"m",0) }
    if pos<0 { return {},false }
    x,slot,v:=container_operand(r,n.args[pos],args[pos])
    if !v.dynamic_array && !v.is_map { return {},false }
    c:=&r.b.index.conditions
    s:=container_state(r,v); next:=s
    result:=Cleanup_Value{}
    param :: proc(n:^ast.Call_Expr,args:[]Cleanup_Value,name:string,position:int)->Loop_Integer {
        if i:=cleanup_argument_index(n.args,name,position); i>=0 { return args[i].integer }
        return {}
    }
    label:=source_slice(r.b.catalog.entries[r.entry].file,x)
    switch name {
    case "clear":
        if v.is_map { container_change_slots(r,n,s,GUARD_TRUE,true) }
        if !v.is_map { next.spare=container_contents_union(r.b.index,s.spare,v.id) }
        for cell in s.cells { container_removed(r,n,cell.key,cell.present); container_removed(r,n,cell.value,cell.present) }
        next.cells={}; next.rest=0; next.length={0,true}
    case "resize","non_zero_resize","shrink","reserve","non_zero_reserve":
        shrinking:=name=="shrink"; reserve:=name=="reserve" || name=="non_zero_reserve"
        size:=param(n,args,"new_cap" if shrinking else "capacity" if reserve else "length",1)
        default_shrink:=shrinking && (v.is_map || cleanup_argument_index(n.args,"new_cap",1)<0 || size.known && size.value<0)
        if default_shrink { size=s.length }
        if shrinking && !v.is_map && size.known && s.capacity.known && size.value>=s.capacity.value {
            return {predicate=GUARD_TRUE if size.value==s.capacity.value else GUARD_FALSE},true
        }
        if !shrinking && size.known && (reserve && s.capacity.known && size.value<=s.capacity.value || size.value<=0 && v.empty) { return {},true }
        within:=size.known && (s.length.known && size.value<=s.length.value || s.capacity.known && size.value<=s.capacity.value)
        success:=GUARD_TRUE
        if shrinking || !within { success=cleanup_decision(c,cleanup_id(r.b.index),GUARD_FALSE,GUARD_TRUE) }
        if shrinking { result.predicate=success }
        if shrinking && !v.is_map && !v.empty && size.known && size.value==0 {
            // mem_resize(ptr, old_size, 0) calls the stored allocator's Free.
            // On error the descriptor still names the original backing.
            idx:=r.b.index
            site:=cleanup_site(r,n,label)
            active:=container_and(r,site.guard,success)
            idx.array_deletes[site.source]=true
            append(&idx.releases,Cleanup_Release{site=site,value=s.storage,slot=slot,allocator=r.ambient,guard=active,argument=pos})
            next.storage=cleanup_id(idx)
            cleanup_link(idx,s.storage,next.storage,kind=.Backing)
            choice:=Cleanup_Backing_Choice{{s.storage,0},{-success,success}}
            idx.loop_choices[next.storage]=choice; idx.backing_choices[next.storage]=choice
        } else if !v.empty && (shrinking || !within) { container_move(r,n,s.storage,success) }
        if v.empty && !shrinking && (!size.known || size.value>0) {
            v=cleanup_grow_container(r,n,x,slot,v,after_call=true); next.storage=v.id
        }
        if !reserve && !v.is_map {
            if name=="non_zero_resize" && (!size.known || !s.length.known || size.value>s.length.value) {
                next.rest=container_contents_union(r.b.index,next.rest,s.spare)
            }
            if !shrinking && (!size.known || !s.length.known || size.value<s.length.value) {
                next.spare=container_contents_union(r.b.index,s.spare,v.id)
            }
            next.cells={}
            for cell in s.cells {
                kept:=cell
                keep:=GUARD_UNKNOWN
                if size.known && cell.lookup.integer { keep=GUARD_TRUE if cell.lookup.number<size.value else GUARD_FALSE }
                else if default_shrink { keep=GUARD_TRUE }
                container_removed(r,n,cell.value,container_and(r,cell.present,container_and(r,success,-keep)))
                kept.present=container_and(r,cell.present,cleanup_or(c,-success,keep))
                container_add(r,&next,kept)
            }
            if size.known && size.value<=0 && success==GUARD_TRUE { next.rest=0 }
            if !shrinking && size.known && (within || success==GUARD_TRUE) { next.length={max(0,size.value),true} }
            else if !(shrinking && (default_shrink || size.known && s.length.known && size.value>=s.length.value)) { next.length={} }
        }
        if shrinking || !within { next.capacity={} }
    case "append","append_elem","append_elems","non_zero_append":
        if v.is_map { return {},false }
        v=cleanup_grow_container(r,n,x,slot,v,after_call=true); next.storage=container_state(r,v).storage
        next.cells={}; for cell in s.cells { container_add(r,&next,cell) }
        for arg,i in args {
            if i==pos { continue }
            if field,ok:=n.args[i].derived.(^ast.Field_Value); ok && name_of(field.field)=="loc" { continue }
            if n.ellipsis.pos.line!=0 && memory_argument(n.args[i]).pos.offset>=n.ellipsis.pos.offset {
                // Expansion copies the source elements, never its descriptor.
                spread:=container_state(r,arg)
                if spread.rest!=0 {
                    item:=cleanup_id(r.b.index)
                    cleanup_link(r.b.index,spread.rest,item,kind=.Extract)
                    container_add(r,&next,{{},0,item,GUARD_UNKNOWN,0,0})
                }
                for cell in spread.cells {
                    at:=Container_Key{}
                    if next.length.known && cell.lookup.integer { at={next.length.value+cell.lookup.number,true} }
                    container_add(r,&next,{at,0,cell.value,cell.present,0,cell.static_value})
                    memory_note_container_write(r,n,slot,label,Cleanup_Value{id=cell.value,static_storage=cell.static_value},.Element,cell.present)
                    if v.shared || r.values[slot].persistent { container_owner_store(r,n,label,slot,cell.value,cell.present) }
                }
                if next.length.known && spread.length.known { next.length.value+=spread.length.value }
                else { next.length={} }
                continue
            }
            stored:=container_stored(r,n,label,arg)
            container_add(r,&next,{{next.length.value,next.length.known},0,stored,GUARD_TRUE,0,arg.static_storage})
            memory_note_container_write(r,n,slot,label,arg,.Element,GUARD_TRUE)
            if v.shared || r.values[slot].persistent { container_owner_store(r,n,label,slot,stored,GUARD_TRUE) }
            if next.length.known { next.length.value+=1 }
        }
        if !next.length.known || !next.capacity.known || next.length.value>next.capacity.value {
            if !v.empty { container_move(r,n,s.storage,GUARD_TRUE) }
            next.capacity={}
        }
    case "ordered_remove","unordered_remove","remove_range","pop","pop_safe","pop_front","pop_front_safe":
        if v.is_map { return {},false }
        pop:=name=="pop" || name=="pop_safe" || name=="pop_front" || name=="pop_front_safe"
        lo:=param(n,args,"lo" if name=="remove_range" else "index",1)
        next.spare=container_contents_union(r.b.index,s.spare,v.id)
        if pop {
            lo={0,true} if name=="pop_front" || name=="pop_front_safe" else Loop_Integer{s.length.value-1,s.length.known}
            result=cleanup_element(r,v,source=n,index=lo)
            if len(additional)>0 && s.length.known { additional[0]={predicate=GUARD_TRUE if s.length.value>0 else GUARD_FALSE} }
        }
        hi:=Loop_Integer{lo.value+1,lo.known}
        if name=="remove_range" { hi=param(n,args,"hi",2) }
        next.cells={}
        for cell in s.cells {
            kept:=cell
            if !lo.known || !hi.known || !cell.lookup.integer {
                kept.present=container_and(r,cell.present,GUARD_UNKNOWN); kept.lookup={}; container_add(r,&next,kept); continue
            }
            i:=cell.lookup.number
            if lo.value<=i && i<hi.value { container_removed(r,n,cell.value,cell.present); continue }
            if name=="unordered_remove" {
                if !s.length.known { kept.lookup={} }
                else if i==s.length.value-1 { kept.lookup.number=lo.value }
            } else if i>=hi.value { kept.lookup.number-=hi.value-lo.value }
            container_add(r,&next,kept)
        }
        if s.length.known {
            if name=="remove_range" && (!hi.known || !lo.known) { next.length={} }
            else { next.length.value=max(0,s.length.value-(hi.value-lo.value if name=="remove_range" else 1)) }
        }
    case: return {},false
    }
    container_write(r,x,slot,v,next)
    return result,true
}


// Project a caller's lookup through the original argument/return edges. Each
// edge keeps its call ID, so a lookup in one caller cannot release another
// caller's entry. For opaque inputs the key/value layer is still known.
Container_Query :: struct { source,dest,event,entry:int, lookup:Container_Key, key:bool }
container_resolve_queries :: proc(b:^Cleanup_Builder) {
    Work :: struct { source,projection:int }
    idx:=b.index
    queue:=make([dynamic]Work,b.scratch); projected:=make(map[int]int,b.scratch)
    for q in b.container_queries {
        clear(&queue); clear(&projected)
        order:=0; r:=Cleanup_Reader{b=b,entry=q.entry,order=&order,guard=GUARD_TRUE}
        b.key_tests=make(map[[2]Container_Key]Cleanup_Predicate,b.scratch)
        root:=cleanup_id(idx); projected[q.source]=root; append(&queue,Work{q.source,root})
        cleanup_link(idx,root,q.dest,evidence=q.event)
        kind:=Cleanup_Edge_Kind.Extract_Key if q.key else .Extract
        for head:=0;head<len(queue);head+=1 {
            row:=queue[head]
            if state,ok:=b.container_states[row.source]; ok {
                sources:=container_sources(&r,state,q.lookup,q.key,false)
                container_pick(&r,row.projection,sources,q.event)
                continue
            }
            edges:=cleanup_edges(idx.backward,row.source)
            copy_flow:=len(edges.arcs)>0 && len(queue)+len(edges.arcs)<=128 && !idx.shared[row.source] && !idx.fallback[row.source]
            for arc in edges.arcs { edge:=cleanup_bound(edges,arc); if edge.kind!=.Flow { copy_flow=false; break } }
            if !copy_flow {
                if len(queue)+len(edges.arcs)>128 { idx.summarized_containers[q.entry]=true }
                from:=cleanup_id(idx)
                cleanup_link(idx,row.source,from,kind=kind)
                cleanup_link(idx,container_guarded(&r,from,GUARD_UNKNOWN),row.projection)
                continue
            }
            for arc in edges.arcs {
                edge:=cleanup_bound(edges,arc)
                from,seen:=projected[edge.to]
                if !seen { from=cleanup_id(idx); projected[edge.to]=from; append(&queue,Work{edge.to,from}) }
                cleanup_link(idx,from,row.projection,-edge.call,edge.path,evidence=edge.evidence)
            }
        }
    }
}
