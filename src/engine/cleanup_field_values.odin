package engine

import "base:runtime"
import "core:mem"
import "core:slice"
import ast "core:odin/ast"
import "core:strings"

Cleanup_Field_Event_Kind :: enum { Access, Birth, Call, Async_Call, Join, Exit }
Cleanup_Field_Event :: struct { kind:Cleanup_Field_Event_Kind, id,previous:int, guards:[2]Cleanup_Predicate, returning:[]int, order:int }
Cleanup_Field_Storage :: struct { object,input,output,type_in,type_out:int, accesses:[dynamic]int, may_write:map[int]bool }

cleanup_inventory_slot :: proc(idx:^Cleanup_Index,binding:int) -> int {
    if slot,ok:=idx.binding_slot[binding]; ok { return slot }
    return binding
}

// The reader copies its cursor at a branch. A join keeps both predecessor
// cursors. Event 0 is the field value on entry to the procedure.
cleanup_field_event :: proc(r:^Cleanup_Reader,kind:Cleanup_Field_Event_Kind,id:int) {
    events:=r.b.field_events[r.entry]
    events.allocator=r.b.work
    append(&events,Cleanup_Field_Event{kind,id,r.cursor,{r.guard,r.guard},r.returning,r.order^})
    r.b.field_events[r.entry]=events
    r.cursor=len(events)
    if kind!=.Access { r.epoch=r.cursor }
}

Cleanup_Record_Path :: struct { record:string, parent:^Cleanup_Record_Path }
Cleanup_Record_Member :: struct { name,embedded:string, copy:bool }

// Copying a fixed array of scalars or a record made entirely of such
// fields cannot transfer a referent. Explicit field reads, writes and
// address-taking still create their own access sites. Keep unknown types,
// pointers, descriptors, raw unions and pointer-sized handles on the graph.
Cleanup_Copy_Types :: struct {
    declarations:map[string]^Catalog_Entry,
    plain:map[string]bool,
}
cleanup_copy_types :: proc(b:^Cleanup_Builder) -> Cleanup_Copy_Types {
    types:=Cleanup_Copy_Types{declarations=make(map[string]^Catalog_Entry,b.work),plain=make(map[string]bool,b.work)}
    for &decl in b.catalog.entries {
        if decl.kind!=.Type || !b.types[decl.key] { continue }
        // Different build arms can give the same name different layouts.
        if decl.key in types.declarations { types.declarations[decl.key]=nil }
        else { types.declarations[decl.key]=&decl }
    }
    return types
}
cleanup_plain_copy :: proc(b:^Cleanup_Builder,types:^Cleanup_Copy_Types,scope:^Catalog_Entry,expr:^ast.Expr,depth:=0) -> bool {
    if expr==nil { return false }
    if depth>=64 { b.index.type_limited=true; return false }
    #partial switch n in expr.derived {
    case ^ast.Enum_Type,^ast.Bit_Set_Type:
        return true
    case ^ast.Array_Type:
        return n.len!=nil && n.tag==nil && cleanup_plain_copy(b,types,scope,n.elem,depth+1)
    case ^ast.Struct_Type:
        if n.fields==nil || n.poly_params!=nil || n.is_raw_union { return false }
        for field in n.fields.list {
            if !cleanup_plain_copy(b,types,scope,field.type,depth+1) { return false }
        }
        return true
    case ^ast.Ident,^ast.Selector_Expr:
        name:=source_slice(scope.file,expr)
        key:=cleanup_type_key(b,scope,name)
        if plain,ok:=types.plain[key]; ok { return plain }
        if decl,known:=types.declarations[key]; known {
            types.plain[key]=false // recursive or incomplete declaration
            if decl!=nil { types.plain[key]=cleanup_plain_copy(b,types,decl,decl.value,depth+1) }
            return types.plain[key]
        }
        return numeric_type(name) || name=="byte" || name=="rune" || name=="bool" || name=="u128" || name=="i128"
    }
    return false
}

// Unknown code can retain the current contents of a record passed to it.
// Observe the fields at the argument site without writing to the receiver.
cleanup_observe_members :: proc(r:^Cleanup_Reader,observation,base:int,record:string,parent:^Cleanup_Record_Path=nil) {
    for p:=parent;p!=nil;p=p.parent { if record==p.record { return } }
    path:=Cleanup_Record_Path{record,parent}
    fields:=r.b.record_fields[record]
    for field in fields {
        if !field.copy || strings.has_prefix(field.name,"$ownership(") { continue }
        value:=cleanup_field_node(r,base,record,field.name,false)
        cleanup_link(r.b.index,value,observation,kind=.Record_Member)
        if r.b.owns[field.embedded] { cleanup_observe_members(r,observation,value,field.embedded,&path) }
    }
}

// When an aggregate is constructed at return, retain the actual argument
// behind a pointer member. Other members use the ordinary snapshot.
Cleanup_Constructor :: struct {
    literal:^ast.Comp_Lit,
    entry, call:int,
    args:[]Cleanup_Value,
    positions:[]int,
}
Cleanup_Return_Projection :: struct { value, actual, formal, call, entry:int }

cleanup_constructor_member :: proc(r:^Cleanup_Reader,ctor:Cleanup_Constructor,record,name:string) -> (child:Cleanup_Constructor,value:int) {
    if ctor.literal==nil { return }
    members:=r.b.record_fields[record]
    for element,i in ctor.literal.elems {
        expr:=element; label:=""
        if field,ok:=element.derived.(^ast.Field_Value); ok { expr=field.value; label=name_of(field.field) }
        else if i<len(members) { label=members[i].name }
        if label!=name { continue }
        expr=ast.unparen_expr(expr)
        if lit,ok:=expr.derived.(^ast.Comp_Lit); ok { child=ctor; child.literal=lit; return }
        if !strings.has_prefix(r.b.field_text[cat(record,".",name)],"^") { return }
        operand:=name_of(expr)
        decl:=&r.b.catalog.entries[ctor.entry]
        for pos,j in ctor.positions {
            if pos<0 || decl.params[pos].name!=operand || ctor.args[j].id==0 { continue }
            value=cleanup_id(r.b.index)
            append(&r.b.return_projections,Cleanup_Return_Projection{value,ctor.args[j].id,r.b.procs[ctor.entry].params[pos],ctor.call,ctor.entry})
            return
        }
        return
    }
    return
}

// Initialize a new record or assign to existing storage. Embedded records
// retain their addresses when their enclosing record is assigned.
cleanup_record_members :: proc(r:^Cleanup_Reader,destination:int,record:string,source:=0,initialize:=true,parent:^Cleanup_Record_Path=nil,carry_contents:=false,transfer:=0,ctor:=Cleanup_Constructor{},copy_event:=0) {
    idx:=r.b.index
    if initialize {
        idx.objects[destination]=record
        cleanup_field_event(r,.Birth,destination)
    }
    // A partially edited source file can describe a recursive by-value type.
    for p:=parent;p!=nil;p=p.parent { if record==p.record { return } }
    path:=Cleanup_Record_Path{record,parent}
    fields:=r.b.record_fields[record]
    for field in fields {
        if !field.copy { continue }
        name:=field.name; child:=field.embedded
        nested:=r.b.owns[child]
        ownership_version:=strings.has_prefix(name,"$ownership(")
        if !nested && source==0 && initialize && !ownership_version { continue }
        nested_ctor,value:=cleanup_constructor_member(r,ctor,record,name)
        if value==0 && source!=0 { value=cleanup_field_node(r,source,record,name,false) }
        if nested {
            if !initialize {
                to:=cleanup_field_node(r,destination,record,name,false)
                cleanup_record_members(r,to,child,value,false,&path,transfer=transfer)
                continue
            }
            object:=cleanup_id(idx)
            cleanup_record_members(r,object,child,value,true,&path,carry_contents,transfer,nested_ctor)
            value=object
        }
        if value==0 {
            value=cleanup_id(idx)
            if ownership_version { r.b.ownership.updates[value]={set_flag=true,set_value=true,predicate=GUARD_FALSE} }
        }
        member:=cleanup_field_node(r,destination,record,name,true,true)
        cleanup_link(idx,value,member,evidence=copy_event if ownership_version else 0)
        if transfer!=0 { idx.order_transfers[{value,member}]=transfer }
        if carry_contents && !ownership_version { cleanup_link(idx,value,destination,kind=.Record_Member) }
    }
}

cleanup_record_lvalue :: proc(expr:^ast.Expr) -> bool {
    #partial switch n in expr.derived {
    case ^ast.Paren_Expr: return cleanup_record_lvalue(n.expr)
    case ^ast.Ident,^ast.Selector_Expr,^ast.Deref_Expr,^ast.Index_Expr: return true
    }
    return false
}

// Bound per-index materialization. Larger arrays and dynamic indexes retain
// the container extraction model. A pointer element is a reference, not an
// embedded record born with the array.
cleanup_pointer_array :: proc(v:Cleanup_Value)->bool {
    return v.fixed_length.known && (strings.has_prefix(v.element_type,"^") || v.element_type=="rawptr" || strings.has_prefix(v.element_type,"[^]"))
}

cleanup_fixed_array :: proc(r:^Cleanup_Reader,v:^Cleanup_Value) {
    if cleanup_pointer_array(v^) {
        // Value copies share the immutable snapshot until either copy writes a cell.
        container_new(r,v^,v.fixed_length,v.fixed_length)
        return
    }
    if !v.fixed_length.known || v.fixed_length.value<=0 || v.fixed_length.value>32 ||
       v.type_scope==nil || strings.has_prefix(v.element_type,"^") { return }
    record:=cleanup_type_key(r.b,v.type_scope,v.element_type)
    if !r.b.owns[record] { return }
    v.fixed_elements=make([]int,v.fixed_length.value,r.b.work)
    for &object in v.fixed_elements {
        object=cleanup_id(r.b.index); cleanup_record_members(r,object,record)
        cleanup_link(r.b.index,object,v.id,kind=.Contains)
    }
}

cleanup_fixed_array_copy :: proc(r:^Cleanup_Reader,destination,source:Cleanup_Value) {
    for object,i in destination.fixed_elements {
        from:=cleanup_element(r,source,index={i,true})
        cleanup_record_members(r,object,r.b.index.objects[object],from.id,false)
    }
}

// A record assignment copies its fields at this point. A pointer, string,
// slice or other descriptor keeps its referent. An embedded record has its
// own field locations in the destination.
cleanup_record_copy :: proc(r:^Cleanup_Reader,source:Cleanup_Value,carry_contents:=false,transfer:=0,copy_event:=0) -> Cleanup_Value {
    if source.id==0 || source.pointer { return source }
    if len(source.fixed_elements)>0 {
        result:=source; result.id=cleanup_id(r.b.index); cleanup_fixed_array(r,&result)
        cleanup_fixed_array_copy(r,result,source)
        return result
    }
    if !r.b.owns[source.members] { return source }
    id:=cleanup_id(r.b.index)
    cleanup_record_members(r,id,source.members,source.id,carry_contents=carry_contents,transfer=transfer,copy_event=copy_event)
    return {id=id,members=source.members}
}

// A by-value result already has a root per call. Its embedded records
// also need distinct addresses in the receiving activation. Pointer members
// still carry the referent that the callee returned.
cleanup_copy_result :: proc(r:^Cleanup_Reader,v:Cleanup_Value,entry:= -1,args:[]Cleanup_Value=nil,positions:[]int=nil) -> Cleanup_Value {
    if v.pointer || !r.b.owns[v.members] { return v }
    fields:=r.b.record_fields[v.members]
    for field in fields {
        if r.b.owns[field.embedded] {
            ctor:=Cleanup_Constructor{}
            if entry>=0 {
                when MEMORY_CHECKPOINT { memory_group_read(r.b,entry) }
                body,block:=r.b.catalog.entries[entry].body.derived.(^ast.Block_Stmt)
                if block && len(body.stmts)==1 {
                    ret,returned:=body.stmts[0].derived.(^ast.Return_Stmt)
                    if returned && len(ret.results)>0 {
                        lit,_:=ast.unparen_expr(ret.results[0]).derived.(^ast.Comp_Lit)
                        ctor={lit,entry,v.id,args,positions}
                    }
                }
            }
            copy:=Cleanup_Value{id=cleanup_id(r.b.index),members=v.members}
            cleanup_record_members(r,copy.id,v.members,v.id,carry_contents=true,ctor=ctor)
            r.b.copied_results[copy.id]=v.id
            return copy
        }
    }
    return v
}

cleanup_field_merge :: proc(idx:^Cleanup_Index,a,b:int) -> int {
    if a==b { return a }
    value:=cleanup_id(idx)
    cleanup_link(idx,a,value); cleanup_link(idx,b,value)
    return value
}

// A formal bound to several operands (for example a variadic argument)
// has no single receiver identity at that call.
cleanup_receiver_operands :: proc(b:^Cleanup_Builder) -> map[[2]int]int {
    actuals:=make(map[[2]int]int,b.scratch)
    for key in b.call_operands {
        binding:=[2]int{key[0],key[1]}
        prior,seen:=actuals[binding]
        actuals[binding]=0 if seen && prior!=key[2] else key[2]
    }
    return actuals
}

// A borrowed result can cross arbitrarily many forwarding wrappers. Prove
// that every return selects the same formal, then use this invocation's
// operand for receiver discovery. Keep real call edges for lifecycle traces.
cleanup_borrowed_receivers :: proc(b:^Cleanup_Builder) -> map[int]int {
    idx:=b.index
    sources:=make(map[int]int,b.scratch)
    for _,info in b.procs { for param in info.params { sources[param]=param } }
    bound:=cleanup_receiver_operands(b)
    borrowed:=make(map[int]int,b.scratch)
    for p in b.return_projections {
        // The formal also receives its other callers. Match the real return
        // edge for value traces and seed receiver discovery from this actual.
        result:=cleanup_id(idx)
        incoming:=cleanup_edges(idx.backward,b.procs[p.entry].result)
        annotation:=cleanup_at(incoming,0).evidence if len(incoming.arcs)==1 else 0
        cleanup_link(idx,p.formal,result,evidence=annotation)
        cleanup_link(idx,result,p.value,-p.call,evidence=memory_add_evidence(idx,.Result,idx.call_sites[p.call],p.call))
        borrowed[p.value]=p.actual
    }
    for changed:=true;changed; {
        changed=false
        for call,targets in idx.call_targets {
            if actual,known:=borrowed[call]; known {
                if sources[call]==0 && sources[actual]!=0 { sources[call]=sources[actual]; changed=true }
                continue
            }
            if len(targets)!=1 { continue }
            entry:=targets[0]; decl:=&b.catalog.entries[entry]
            if len(decl.results)==0 || !strings.has_prefix(decl.results[0].type_name,"^") ||
               !b.owns[cleanup_type_key(b,decl,decl.results[0].type_name)] { continue }
            info:=b.procs[entry]; returns:=cleanup_edges(idx.backward,info.result)
            formal:=0
            for arc in returns.arcs {
                edge:=cleanup_bound(returns,arc)
                operand:=sources[edge.to]
                if operand==0 || edge.kind!=.Flow || edge.call!=0 || formal!=0 && operand!=formal { formal=0; break }
                formal=operand
            }
            actual,ok:=bound[{call,formal}]
            if formal==0 || !ok || actual==0 { continue }
            borrowed[call]=actual
            sources[call]=sources[actual]
            changed=true
        }
    }
    return borrowed
}

// A call producing a fresh pointer to a record creates a distinct receiver.
// Returning a borrowed pointer retains its original identity. Forwarders of
// a proven fresh result can themselves produce fresh receivers.
cleanup_fresh_record_results :: proc(b:^Cleanup_Builder) {
    idx:=b.index
    births:map[int]int
    for a in idx.allocations { if a.value in idx.objects { births[a.value]=a.site.entry } }
    for changed:=true;changed; {
        changed=false
        for call,targets in idx.call_targets {
            if len(targets)!=1 || call in b.fresh_results { continue }
            if cleanup_bind_record_result(b,call,targets[0],births) {
                births[call]=idx.call_sites[call].entry; changed=true
            }
        }
    }
}
cleanup_bind_record_result :: proc(b:^Cleanup_Builder,call,entry:int,births:map[int]int) -> bool {
    idx:=b.index; decl:=&b.catalog.entries[entry]
    if len(decl.results)==0 { return false }
    typ:=decl.results[0].type_name
    record:=cleanup_type_key(b,decl,typ)
    if !b.owns[record] { return false }
    pointer:=strings.has_prefix(typ,"^")
    sources:=cleanup_edges(idx.backward,b.procs[entry].result)
    if len(sources.arcs)==0 { return false }
    for arc in sources.arcs {
        source:=cleanup_bound(sources,arc)
        owner,local:=births[source.to]
        if pointer && (!local || owner!=entry) || idx.objects[source.to]!=record ||
           source.evidence==0 || idx.evidence[source.evidence-1].kind!=.Return { return false }
    }
    objects:=b.fresh_results[call]
    for arc in sources.arcs {
        source:=cleanup_bound(sources,arc)
        memory_append_unique(&objects,source.to)
        b.returned_objects[source.evidence]=source.to
    }
    idx.objects[call]=record; b.fresh_results[call]=objects
    return true
}
cleanup_returned_member :: proc(b:^Cleanup_Builder,object,slot:int) -> int {
    key:=[2]int{object,slot}
    if existing,ok:=b.returned_members[key]; ok { return existing }
    value:=cleanup_id(b.index); b.returned_members[key]=value; return value
}

Cleanup_Field_Summary :: struct { input,output,receiver:int, written:bool, accesses:[dynamic]int, changes:bool }

// Build value flow for one concrete object's field. Each procedure that
// accesses it, or calls such a procedure, takes its current value as an
// implicit input and returns the value left by its writes. The call tags
// use the same matched-call search as ordinary parameters and results.
cleanup_link_field_values :: proc(b:^Cleanup_Builder,storage:map[int]Cleanup_Field_Storage,points:map[int][dynamic]int) {
    idx:=b.index
    prepare:=bench_now()
    targets:=idx.call_targets
    open_calls:=make(map[int]bool,b.scratch)
    for call in idx.indirect { if call.possible_external { open_calls[call.call]=true } }
    parents:=make(map[int][dynamic]int,b.scratch)
    for call,entries in targets {
        for entry in entries {
            list:=parents[entry]; append(&list,idx.call_sites[call].entry); parents[entry]=list
        }
    }
    access_entry:=make([]int,len(idx.fields),b.scratch)
    access_cursor:=make([]int,len(idx.fields),b.scratch)
    control_cursors:=make(map[int][]int,b.scratch)
    target_count:=make([]int,len(idx.fields),b.scratch)
    // Thread a concrete object's state through procedures that can carry
    // its address. When it travels through unrelated external/global state,
    // keep that flow on the object's shared slot.
    available:=make(map[[2]int]bool,b.scratch)
    for entry,info in b.procs {
        for params in ([2][]int{info.params[:],info.results[:]}) {
            for id in params {
                objects:=points[id]
                for fact in objects { available[{cleanup_fact_value(fact),entry}]=true }
            }
        }
    }
    // A wrapper may receive the enclosing record and pass an embedded
    // member onward. Its own formal then only names the enclosing object.
    for operand in b.call_operands {
        entry:=idx.call_sites[operand[0]].entry
        objects:=points[operand[2]]
        for fact in objects {
            if fact%CLEANUP_LAYERS==1 { available[{cleanup_fact_value(fact),entry}]=true }
        }
    }
    // A write through an unresolved address may replace a visible object's
    // current field. Insert it at its execution point, retaining the prior
    // value on the path where the receiver was a different object.
    unknown_writes:=make(map[int][dynamic]int,b.scratch)
    for access,i in idx.fields {
        if !access.write || !idx.fallback[access.node] || len(cleanup_edges(idx.backward,access.node).arcs)==0 { continue }
        slot:=idx.field_slot[access.node]; list:=unknown_writes[slot]
        append(&list,i); unknown_writes[slot]=list
    }
    for read in idx.reads {
        if !read.unknown { continue }
        objects:=points[read.value]
        for fact in objects { if fact%CLEANUP_LAYERS==1 { available[{cleanup_fact_value(fact),read.site.entry}]=true } }
    }
    for _,&field in storage {
        if field.object==0 || field.type_out==0 { continue }
        writes:=unknown_writes[field.type_out]
        for i in writes {
            if idx.shared[field.object] || available[{field.object,idx.fields[i].entry}] {
                if !slice.contains(field.accesses[:],i) {
                    append(&field.accesses,i); field.may_write[i]=true
                }
            }
        }
    }
    actuals:=cleanup_receiver_operands(b)
    formals:=make(map[int]bool,b.scratch)
    for _,proc_info in b.procs { for p in proc_info.params { formals[p]=true } }
    published:=make(map[int]bool,b.scratch)
    for _,object in b.returned_objects { published[object]=true }
    incoming:=make(map[int][dynamic]Cleanup_Field_Cursor,b.scratch)
    births:=make(map[int][dynamic]Cleanup_Field_Cursor,b.scratch)
    largest:=0
    for entry,events in b.field_events {
        largest=max(largest,len(events))
        // Always replay branch changes and both referenced cursors. An
        // unrelated birth or call on a straight run leaves the value intact.
        // Index those by the object born and by each possible callee.
        keep:=make([]bool,len(events)+1,b.scratch)
        for event,i in events {
            cursor:=i+1
            if event.kind==.Exit || event.kind==.Join { keep[cursor]=true }
            if event.previous!=i { keep[cursor]=true; keep[event.previous]=true }
            if event.kind==.Join { keep[event.id]=true }
            if event.kind==.Birth || event.kind==.Call && event.id in b.fresh_results { available[{event.id,entry}]=true }
            if event.kind==.Access {
                access_entry[event.id]=entry
                access_cursor[event.id]=cursor
                objects:=points[idx.fields[event.id].base]
                for fact in objects { available[{cleanup_fact_value(fact),entry}]=true }
            }
        }
        cursors:=make([dynamic]int,b.scratch)
        for event,i in events {
            cursor:=i+1
            if keep[cursor] { append(&cursors,cursor) }
            call:=event.kind==.Call || event.kind==.Async_Call
            if event.kind==.Birth || call && event.id in b.fresh_results {
                _,row,_,_:=map_entry(&births,event.id)
                row.allocator=b.scratch; append(row,{entry,cursor})
            }
            if call {
                callees:=targets[event.id]
                for target in callees {
                    _,row,_,_:=map_entry(&incoming,target)
                    row.allocator=b.scratch; append(row,{entry,cursor})
                }
            }
        }
        control_cursors[entry]=cursors[:]
    }
    for _,field in storage { for fi in field.accesses { target_count[fi]+=1 } }
    versions:=make([]int,largest+1,b.scratch)
    scratch:mem.Dynamic_Arena
    mem.dynamic_arena_init(&scratch,runtime.heap_allocator(),runtime.heap_allocator())
    defer mem.dynamic_arena_destroy(&scratch)
    temp:=mem.dynamic_arena_allocator(&scratch)
    pass:=Cleanup_Field_Pass{
        builder=b,targets=targets,parents=parents,open_calls=open_calls,available=available,
        access_entry=access_entry,access_cursor=access_cursor,target_count=target_count,
        versions=versions,control_cursors=control_cursors,actuals=actuals,formals=formals,points=points,
        incoming=incoming,births=births,published=published,receivers=make(map[int]Cleanup_Field_Receivers,b.scratch),
    }
    // Allocate field versions in source-stable order, including when a
    // bounded evidence query can only visit a prefix of their edges.
    Field_Key :: struct { object:int, name:string, slot:int }
    ordered:=make([dynamic]Field_Key,0,len(storage),b.scratch)
    for slot,field in storage {
        append(&ordered,Field_Key{field.object,idx.fields[field.accesses[0]].name,slot})
    }
    slice.sort_by(ordered[:],proc(a,b:Field_Key)->bool {
        if a.object!=b.object { return a.object<b.object }
        // Unknown receivers of unrelated record types can share a field
        // name. Break that tie by the unique slot, never by map iteration.
        return a.name<b.name if a.name!=b.name else a.slot<b.slot
    })
    batch:=Cleanup_Edge_Batch{links=make([dynamic]Cleanup_Buffered_Link,b.scratch),rows=make([dynamic]Cleanup_Pending_Row,b.scratch)}
    batch.events.allocator=b.scratch
    idx.batch=&batch
    defer { idx.batch=nil }
    bench_end(.field_prepare,prepare)
    base_id:=idx.next
    versions_clock:=bench_now()
    for key in ordered {
        if cleanup_stopping(idx) { return }
        field:=storage[key.slot]
        mem.dynamic_arena_reset(&scratch)
        cleanup_link_field(&pass,field,temp)
    }
    flush:=bench_now()
    cleanup_flush_edges(idx)
    bench_end(.field_flush,flush)
    bench_add(.field_ids,idx.next-base_id); bench_add(.field_scanned,pass.scanned)
    bench_end(.field_versions,versions_clock)
    bt_field_origins:=bench_now()
    cleanup_field_origins(idx,b.scratch)
    bench_end(.field_origins,bt_field_origins)
}

Cleanup_Field_Pass :: struct {
    builder:^Cleanup_Builder,
    targets,parents:map[int][dynamic]int,
    open_calls:map[int]bool,
    available:map[[2]int]bool,
    access_entry,access_cursor,target_count,versions:[]int,
    control_cursors:map[int][]int,
    actuals:map[[2]int]int,
    formals:map[int]bool,
    points:map[int][dynamic]int,
    incoming,births:map[int][dynamic]Cleanup_Field_Cursor,
    published:map[int]bool,
    receivers:map[int]Cleanup_Field_Receivers,
    scanned:int,
}

// The layer-one projection is immutable after the points-to fixpoint.
// Each fact occurs once per row. Preserve unknown alternatives separately
// so an absent object can only be excluded by a nonempty closed set.
Cleanup_Field_Receivers :: struct { objects:[]int, unknown:bool }

cleanup_field_match :: proc(pass:^Cleanup_Field_Pass,actual,object:int)->(excluded,ambiguous:bool) {
    idx:=pass.builder.index
    open:=idx.points_limited || idx.fallback[actual]
    facts:=pass.points[actual]
    matched,unknown:=false,false
    count:=0
    if len(facts)<16 {
        when MEMORY_BENCH { pass.scanned+=len(facts) }
        for fact in facts {
            if fact%CLEANUP_LAYERS!=1 { continue }
            id:=cleanup_fact_value(fact)
            count+=1
            if id==object { matched=true }
            else if id not_in idx.objects { unknown=true }
        }
    } else {
        row,found:=pass.receivers[actual]
        if !found {
            context.allocator=pass.builder.scratch
            when MEMORY_BENCH { pass.scanned+=len(facts) }
            ids:=make([]int,len(facts))
            n:=0
            for fact in facts {
                if fact%CLEANUP_LAYERS!=1 { continue }
                id:=cleanup_fact_value(fact)
                if id not_in idx.objects { row.unknown=true }
                ids[n]=id; n+=1
            }
            row.objects=ids[:n]
            slice.sort(row.objects)
            pass.receivers[actual]=row
        }
        _,matched=slice.binary_search(row.objects,object)
        count=len(row.objects); unknown=row.unknown
    }
    // A matching external identity alone was never an extra alternative.
    if matched { return false,open || count>1 }
    return count>0 && !unknown && !open,true
}

Cleanup_Field_Cursor :: struct { entry,cursor:int }


// If every direct or nested access to this field goes through one formal,
// its input and output apply only to the object bound at this invocation.
// A global access, multiple roots, or recursion keeps the general summary.
cleanup_field_receiver :: proc(pass:^Cleanup_Field_Pass,summaries:map[int]Cleanup_Field_Summary,entry:int) -> int {
    info:=&summaries[entry]
    if info.receiver!=0 { return info.receiver }
    info.receiver= -1
    receiver:=0
    events:=pass.builder.field_events[entry]
    for cursor in info.accesses {
        base:=pass.builder.index.fields[events[cursor-1].id].base
        if !pass.formals[base] || receiver!=0 && receiver!=base { return -1 }
        receiver=base
    }
    calls:=pass.builder.index.entry_calls[entry]
    for call in calls {
        targets:=pass.targets[call]
        for target in targets {
            if target not_in summaries { continue }
            formal:=cleanup_field_receiver(pass,summaries,target)
            base:=pass.actuals[{call,formal}]
            if !pass.formals[base] || receiver!=0 && receiver!=base { return -1 }
            receiver=base
        }
    }
    if receiver!=0 { info.receiver=receiver }
    return info.receiver
}


cleanup_link_field :: proc(pass:^Cleanup_Field_Pass,field:Cleanup_Field_Storage,temp:mem.Allocator) {
    idx:=pass.builder.index
    _,any_write:=pass.builder.fresh_results[field.object]
    for fi in field.accesses {
        access:=idx.fields[fi]
        if access.write && len(cleanup_edges(idx.backward,access.node).arcs)>0 { any_write=true; break }
    }
    if !any_write {
        for fi in field.accesses {
            access:=idx.fields[fi]
            if access.write { continue }
            cleanup_link(idx,field.input,access.node)
            if pass.target_count[fi]==1 { idx.field_origin[access.node]=field.input }
        }
        return
    }
    timer:=bench_now()
    parent_checks:=0
    summaries:=make(map[int]Cleanup_Field_Summary,temp)
    queue:=make([dynamic]int,temp)
    if field.object in pass.builder.fresh_results {
        // Publishing the new receiver writes its initial field state even
        // when the caller immediately stores it for another entry point.
        entry:=idx.call_sites[field.object].entry
        summaries[entry]={written=true}; append(&queue,entry)
    }
    for fi in field.accesses {
        access:=idx.fields[fi]
        // An address passed to a callee only writes here when a write
        // through that parameter was actually found.
        if access.write && len(cleanup_edges(idx.backward,access.node).arcs)==0 { continue }
        entry:=pass.access_entry[fi]
        info,seen:=summaries[entry]
        info.accesses.allocator=temp
        append(&info.accesses,pass.access_cursor[fi])
        if !seen || access.write && !info.written {
            info.written=info.written || access.write
            append(&queue,entry)
        }
        summaries[entry]=info
    }
    for head:=0;head<len(queue);head+=1 {
        entry:=queue[head]; writes:=summaries[entry].written
        callers:=pass.parents[entry]
        when MEMORY_BENCH { parent_checks+=len(callers) }
        for parent in callers {
            if !pass.available[{field.object,parent}] { continue }
            info,seen:=summaries[parent]
            if !seen || writes && !info.written {
                info.written=info.written || writes
                summaries[parent]=info
                append(&queue,parent)
            }
        }
    }
    entries:=make([dynamic]int,0,len(summaries),temp)
    for entry in summaries { append(&entries,entry) }; slice.sort(entries[:])
    for entry in entries {
        info:=&summaries[entry]; slice.sort(info.accesses[:])
        info.input=cleanup_id(idx); idx.order_field_inputs[info.input]=field.object
        if info.written { info.output=cleanup_id(idx) }
    }
    bench_add(.field_parents,parent_checks); bench_add(.field_summaries,len(entries))
    bench_lap(.field_closure,&timer)
    for entry in entries { _=cleanup_field_receiver(pass,summaries,entry) }
    bench_lap(.field_receivers,&timer)
    // Receiver inference needs the access-only lists. Once it finishes,
    // reuse their storage to merge the relevant calls and births in source
    // order. Multiple eligible targets still execute a single call event.
    schedule :: proc(summaries:map[int]Cleanup_Field_Summary,sites:[]Cleanup_Field_Cursor,changes:bool,temp:mem.Allocator) {
        for site in sites {
            if site.entry not_in summaries { continue }
            info:=&summaries[site.entry]
            info.changes=info.changes || changes
            info.accesses.allocator=temp
            append(&info.accesses,site.cursor)
        }
    }
    schedule(summaries,pass.births[field.object][:],true,temp)
    for entry in entries { schedule(summaries,pass.incoming[entry][:],summaries[entry].written,temp) }
    publishes:=field.object in pass.published
    bench_lap(.field_schedule,&timer)
    defer bench_end(.field_bodies,timer)
    for entry in entries {
        info:=summaries[entry]
        slice.sort(info.accesses[:])
        cleanup_field_procedure(pass,field,summaries,entry,info,publishes)
    }
}

cleanup_field_procedure :: proc(pass:^Cleanup_Field_Pass,field:Cleanup_Field_Storage,summaries:map[int]Cleanup_Field_Summary,entry:int,info:Cleanup_Field_Summary,publishes:bool) {
    idx:=pass.builder.index; versions:=pass.versions
    slot:=idx.field_slot[idx.fields[field.accesses[0]].node]
    callers:=pass.parents[entry]
    external:=len(callers)==0
    for parent in callers {
        if _,bound:=summaries[parent]; !bound { external=true; break }
    }
    if external {
        // State can also be passed between independent entry points
        // by a field or global outside the indexed call stack.
        cleanup_link(idx,field.input,info.input)
        cleanup_link(idx,info.output,field.output)
    }
    // A write through an unresolved receiver can reach this object
    // between procedures. A read of such a receiver can see it too.
    cleanup_link(idx,field.type_in,info.input)
    cleanup_link(idx,info.output,field.type_out)
    versions[0]=info.input
    events:=pass.builder.field_events[entry]
    // A read-only body with no birth, writing target or published result
    // has one invariant value. Calls and reads still emit their own edges.
    invariant:=!info.written && !info.changes && !publishes
    controls:=pass.control_cursors[entry] if !invariant else nil
    calls,targets,matches_count,fact_count:=0,0,0,0
    when MEMORY_BENCH {
        defer {
            bench_add(.field_controls,len(controls)); bench_add(.field_calls,calls)
            bench_add(.field_targets,targets); bench_add(.field_matches,matches_count); bench_add(.field_facts,fact_count)
        }
    }
    a,c:=0,0
    value:=info.input
    for a<len(info.accesses) || c<len(controls) {
        cursor:=len(events)+1
        if c<len(controls) { cursor=controls[c] }
        if a<len(info.accesses) { cursor=min(cursor,info.accesses[a]) }
        scheduled:=a<len(info.accesses) && info.accesses[a]==cursor
        if scheduled { a+=1 }
        if c<len(controls) && controls[c]==cursor { c+=1 }
        event:=events[cursor-1]
        if event.kind!=.Access {
            for a<len(info.accesses) && info.accesses[a]==cursor { a+=1 }
        }
        if !invariant && event.previous!=cursor-1 { value=versions[event.previous] }
        // A control predecessor can itself be an irrelevant call, birth
        // or field access. Preserve its cursor without resolving the event.
        if !scheduled && event.kind!=.Join && event.kind!=.Exit {
            versions[cursor]=value
            continue
        }
        switch event.kind {
        case .Birth:
            if event.id==field.object { value=cleanup_id(idx) }
        case .Join:
            previous,other:=value,versions[event.id]; value=cleanup_field_merge(idx,previous,other)
            if previous!=other {
                if event.guards[0]!=GUARD_TRUE { idx.order_guards[{previous,value}]=event.guards[0] }
                if event.guards[1]!=GUARD_TRUE { idx.order_guards[{other,value}]=event.guards[1] }
            }
        case .Exit:
            for returning in (event.returning if publishes else nil) {
                if object,ok:=pass.builder.returned_objects[returning]; !ok || object!=field.object { continue }
                published:=cleanup_returned_member(pass.builder,field.object,slot)
                step:=idx.evidence[returning-1]
                // The pointer to return has been selected. Its fields can
                // still change while deferred writes unwind before delivery.
                step.site.order=event.order
                cleanup_link(idx,value,published,evidence=memory_add_evidence(idx,.Return,step.site))
            }
            cleanup_link(idx,value,info.output)
            if info.output!=0 {
                key:=[2]int{value,info.output}
                first,seen:=idx.order_exit_guards[key]
                if !seen { idx.order_exit_guards[key]=event.guards[0] }
                else if first!=event.guards[0] {
                    others:=idx.other_exit_guards[key]
                    if !slice.contains(others[:],event.guards[0]) {
                        append(&others,event.guards[0]); idx.other_exit_guards[key]=others
                    }
                }
            }
        case .Access:
            access:=idx.fields[event.id]
            unknown:=field.may_write[event.id] || field.object!=0 && idx.fallback[access.node] && info.receiver!=access.base
            exact:=field.object==0 || !unknown && (pass.target_count[event.id]==1 || info.receiver==access.base)
            if access.write {
                if exact && access.replace { value=access.node }
                else {
                    previous:=value; value=cleanup_field_merge(idx,previous,access.node)
                    if guard,assigned:=pass.builder.field_write_guards[event.id]; assigned && previous!=value {
                        idx.order_guards[{access.node,value}]=guard
                        if exact { idx.order_guards[{previous,value}]= -guard }
                    }
                    if unknown && value!=previous {
                        idx.uncertain_receiver[value]=true
                        idx.order_guards[{access.node,value}]=GUARD_UNKNOWN
                        if access.replace { idx.order_guards[{previous,value}]=GUARD_UNKNOWN }
                    } else if !exact && value!=previous {
                        if idx.variable_index[access.base] { idx.uncertain_receiver[value]=true }
                        idx.receiver_edges[{access.node,value}]={access.base,field.object,false}
                        if access.replace { idx.receiver_edges[{previous,value}]={access.base,field.object,true} }
                    }
                }
            } else {
                cleanup_link(idx,value,access.node)
                if idx.variable_index[access.base] { idx.uncertain_receiver[access.node]=true }
                if pass.target_count[event.id]==1 && !unknown { idx.field_origin[access.node]=value }
                else { idx.receiver_edges[{value,access.node}]={access.base,field.object,false} }
            }
        case .Call,.Async_Call:
            if event.id==field.object && event.id in pass.builder.fresh_results {
                originals:=pass.builder.fresh_results[event.id]
                value=cleanup_id(idx)
                for object in originals {
                    from:=cleanup_returned_member(pass.builder,object,slot)
                    annotation:=memory_add_evidence(idx,.Result,idx.call_sites[event.id],event.id)
                    cleanup_link(idx,from,value,-event.id,evidence=annotation)
                }
                break
            }
            entries:=pass.targets[event.id]; after:=0; keeps_input:=event.kind==.Async_Call || pass.open_calls[event.id]
            when MEMORY_BENCH { calls+=1; targets+=len(entries) }
            for target in entries {
                callee,uses:=summaries[target]
                ambiguous:=false
                if uses && callee.receiver>0 && field.object!=0 {
                    actual:=pass.actuals[{event.id,callee.receiver}]
                    if actual!=info.receiver || info.receiver<=0 {
                        when MEMORY_BENCH { matches_count+=1; fact_count+=len(pass.points[actual]) }
                        excluded:bool
                        excluded,ambiguous=cleanup_field_match(pass,actual,field.object)
                        if excluded { keeps_input=true; continue }
                        if ambiguous { keeps_input=true }
                    }
                }
                if uses {
                    input:=value
                    if ambiguous {
                        input=cleanup_id(idx); idx.uncertain_receiver[input]=true
                        cleanup_link(idx,value,input)
                    }
                    cleanup_link(idx,input,callee.input,event.id)
                }
                if !callee.written { keeps_input=true; continue }
                if after==0 { after=cleanup_id(idx) }
                cleanup_link(idx,callee.output,after,-event.id)
                if ambiguous { idx.uncertain_receiver[after]=true }
            }
            if after!=0 {
                if keeps_input { cleanup_link(idx,value,after) }
                value=after
            }
        }
        versions[cursor]=value
    }
}

cleanup_field_origins :: proc(idx:^Cleanup_Index,scratch:mem.Allocator) {
    // Reads and shallow copies of a single known value retain its identity
    // for use-after-release and double-release checks.
    copies:=make(map[int]int,scratch)
    for node,value in idx.field_origin { copies[node]=value }
    for field in idx.fields {
        if !field.replace { continue }
        incoming:=cleanup_edges(idx.backward,field.node)
        if len(incoming.arcs)==1 {
            edge:=cleanup_at(incoming,0)
            if edge.call==0 && edge.kind==.Flow { copies[field.node]=edge.to }
        }
    }
    for _,&value in idx.field_origin {
        for next,ok:=copies[value]; ok; next,ok=copies[value] {
            value=next
        }
    }
}
