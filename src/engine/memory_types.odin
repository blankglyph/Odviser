package engine

import "core:fmt"
import "core:mem"
import "base:runtime"
import ast "core:odin/ast"
import "core:slice"
import "core:strings"

// Indexed by the catalog declaration and the solver's receiver-field slot.
// A declaration describes storage shape. Individual writes and cleanup calls
// retain their own value, predicate and source identity.
Memory_Field_Part :: enum { Field, Backing, Key, Value, Element }
Memory_Field_Shape :: enum { Reference, Map, Array, Embedded, Pointee, Opaque }
Memory_Type_Field :: struct {
    name,typ,nested,key_record,element_record:string, site:Cleanup_Site, shape:Memory_Field_Shape,
    slot:int, writes,releases:[dynamic]int,
    nested_writes:[dynamic]Memory_Nested_Write,
}
Memory_Nested_Write :: struct { write:int, path:string }
Memory_Record :: struct { entry:int, fields:[dynamic]int }
Memory_Stored_Input :: struct { value,borrow,static_storage:int, site:Cleanup_Site }
Memory_Field_Write :: struct {
    field,value,borrow,static_storage:int, part:Memory_Field_Part,
    site,insertion:Cleanup_Site, cleared,fresh,conditional_member,partial_contents:bool,
    children:[]Memory_Nested_Write,
}
Memory_Type_Index :: struct {
    records:[dynamic]Memory_Record, fields:[dynamic]Memory_Type_Field, writes:[dynamic]Memory_Field_Write,
    by_key,record_by_key:map[string]int, by_slot:map[int]int,
    conditions:map[int]Cleanup_Site,
}

Memory_Field_Description :: struct { shape:Memory_Field_Shape, nested,key,element,requires:string, relevant:bool }
// Only the immediate record type is relevant for a nested-type link. Avoid
// recursively expanding entire containers (including recursive type aliases).
memory_record_target :: proc(b:^Cleanup_Builder,decls:map[string]^Catalog_Entry,entry:^Catalog_Entry,expr:^ast.Expr,depth:=0)->string {
    if expr==nil { return "" }
    if depth>=32 { b.index.type_limited=true; return "" }
    #partial switch n in ast.unparen_expr(expr).derived {
    case ^ast.Pointer_Type: return memory_record_target(b,decls,entry,n.elem,depth+1)
    case ^ast.Multi_Pointer_Type: return memory_record_target(b,decls,entry,n.elem,depth+1)
    case ^ast.Distinct_Type: return memory_record_target(b,decls,entry,n.type,depth+1)
    case ^ast.Ident,^ast.Selector_Expr:
        decl:=decls[cleanup_type_key(b,entry,source_slice(entry.file,expr))]
        if decl==nil { return "" }
        if _,record:=decl.value.derived.(^ast.Struct_Type); record { return decl.key }
        return memory_record_target(b,decls,decl,decl.value,depth+1)
    }
    return ""
}
memory_field_shape :: proc(b:^Cleanup_Builder,decls:map[string]^Catalog_Entry,entry:^Catalog_Entry,expr:^ast.Expr,depth:=0,for_ownership:=false)->Memory_Field_Description {
    if expr==nil { return {} }
    if depth>=32 { b.index.type_limited=true; return {} }
    context.allocator=b.work
    #partial switch n in ast.unparen_expr(expr).derived {
    case ^ast.Distinct_Type: return memory_field_shape(b,decls,entry,n.type,depth+1,for_ownership)
    case ^ast.Proc_Type: return {relevant=for_ownership}
    case ^ast.Map_Type:
        return {shape=.Map,key=memory_record_target(b,decls,entry,n.key),element=memory_record_target(b,decls,entry,n.value),relevant=true}
    case ^ast.Dynamic_Array_Type:
        return {shape=.Array,element=memory_record_target(b,decls,entry,n.elem),relevant=true}
    case ^ast.Fixed_Capacity_Dynamic_Array_Type:
        item:=memory_field_shape(b,decls,entry,n.elem,depth+1,for_ownership)
        return {element=item.nested,requires=item.requires,relevant=item.relevant}
    case ^ast.Array_Type:
        item:=memory_field_shape(b,decls,entry,n.elem,depth+1,for_ownership)
        if n.len==nil { return {element=item.nested,relevant=true} }
        return {element=item.nested,requires=item.nested if item.shape==.Embedded else item.requires,relevant=item.relevant}
    case ^ast.Pointer_Type,^ast.Multi_Pointer_Type: return {shape=.Pointee,nested=memory_record_target(b,decls,entry,expr),relevant=true}
    case ^ast.Ident,^ast.Selector_Expr:
        name:=source_slice(entry.file,expr)
        key:=cleanup_type_key(b,entry,name)
        if decl:=decls[key]; decl!=nil {
            if _,record:=decl.value.derived.(^ast.Struct_Type); record { return {shape=.Embedded,nested=decl.key,requires=decl.key,relevant=true} }
            return memory_field_shape(b,decls,decl,decl.value,depth+1,for_ownership)
        }
        if name=="string" || name=="cstring" || name=="rawptr" { return {relevant=true} }
        if _,qualified:=expr.derived.(^ast.Selector_Expr); qualified { return {shape=.Opaque,relevant=!for_ownership} }
    }
    return {}
}

memory_mark_record_types :: proc(b:^Cleanup_Builder,decls:map[string]^Catalog_Entry,relevant:^map[string]bool,for_ownership:bool) {
    for changed:=true;changed; {
        changed=false
        for key,decl in decls {
            if relevant[key] { continue }
            record,ok:=decl.value.derived.(^ast.Struct_Type); if !ok || record.fields==nil { continue }
            for f in record.fields.list {
                desc:=memory_field_shape(b,decls,decl,f.type,for_ownership=for_ownership)
                if desc.relevant && (desc.requires=="" || relevant[desc.requires]) {
                    relevant[key]=true; changed=true; break
                }
            }
        }
    }
}

memory_type_declarations :: proc(b:^Cleanup_Builder,include_tests:bool,choices:map[Source_Location]Body_When_Choice) {
    t:=&b.index.type_memory
    decls:=make(map[string]^Catalog_Entry,b.work)
    for &entry in b.catalog.entries {
        if entry.kind==.Type && entry.value!=nil && entry.active && entry.project_source && (!entry.test_file || include_tests) &&
           choices[entry.source]!=.No { decls[entry.key]=&entry }
    }
    // The inventory includes opaque external fields. Ownership needs a known
    // reference-bearing field before it creates slots on each instance.
    relevant:=make(map[string]bool,b.work)
    memory_mark_record_types(b,decls,&relevant,false)
    memory_mark_record_types(b,decls,&b.owns,true)
    for &entry,ei in b.catalog.entries {
        if entry.kind!=.Type || !entry.project_source || !entry.active || entry.test_file && !include_tests ||
           choices[entry.source]==.No || entry.value==nil { continue }
        record,ok:=entry.value.derived.(^ast.Struct_Type)
        if !ok || record.fields==nil { continue }
        description:=Memory_Record{entry=ei}
        for f in record.fields.list {
            desc:=memory_field_shape(b,decls,&entry,f.type)
            if !desc.relevant || desc.requires!="" && !relevant[desc.requires] { continue }
            for ident in f.names {
                name:=name_of(ident); key:=cat(entry.key,".",name)
                id:=len(t.fields)
                site:=Cleanup_Site{entry=ei,source=location(ident),text=source_slice(entry.file,f),label=name}
                append(&t.fields,Memory_Type_Field{name=name,typ=source_slice(entry.file,f.type),nested=desc.nested,key_record=desc.key,element_record=desc.element,site=site,shape=desc.shape})
                append(&description.fields,id); t.by_key[key]= -1 if key in t.by_key else id+1
            }
        }
        if len(description.fields)>0 {
            t.record_by_key[entry.key]= -1 if entry.key in t.record_by_key else len(t.records)+1; append(&t.records,description)
        }
    }
}

memory_note_field_write :: proc(r:^Cleanup_Reader,slot:int,v:Cleanup_Value,site:Cleanup_Site,part:=Memory_Field_Part.Field,cleared:=false,dest:^ast.Expr=nil,literal:=0,insertion:=Cleanup_Site{},conditional_member:=false,field_id:=0) {
    t:=&r.b.index.type_memory
    id:=field_id if field_id!=0 else t.by_slot[cleanup_inventory_slot(r.b.index,slot)]
    if id<=0 || site.guard==GUARD_FALSE { return }
    field:=&t.fields[id-1]
    part:=part
    if part==.Field && (field.shape==.Map || field.shape==.Array) { part=.Backing }
    wi:=len(t.writes)
    if literal!=0 {
        writes:=r.b.literal_writes[literal]; writes.allocator=r.b.work; append(&writes,wi); r.b.literal_writes[literal]=writes
    }
    children:=[dynamic]Memory_Nested_Write{}
    if field.shape==.Embedded {
        members:=r.b.literal_writes[v.id]
        for child in members {
            write:=t.writes[child]
            // A by-value copy may follow writes through aliases. An old literal
            // alone no longer proves which members were copied.
            if !memory_field_birth(write.site,site) { continue }
            nested:=t.fields[write.field]
            append(&children,Memory_Nested_Write{child,cat(field.name,".",nested.name)})
            for descendant in write.children {
                append(&children,Memory_Nested_Write{descendant.write,cat(field.name,".",descendant.path)})
            }
        }
        append(&field.nested_writes,..children[:])
    }
    if dest!=nil { memory_nested_field_write(r,dest,wi,id) }
    append(&field.writes,wi)
    borrow:=v.backing_borrow
    if borrow>0 {
        link:=r.b.index.backing_borrows[borrow-1]
        if link.unknown || link.copy_only || link.alternatives!={} { borrow=0 }
    }
    value:=v.id
    state,known:=r.b.container_states[value]
    if part==.Backing { value=container_backing(r.b.index,value) }
    append(&t.writes,Memory_Field_Write{field=id-1,value=value,borrow=borrow,static_storage=v.static_storage,cleared=cleared,
        part=part,site=site,insertion=insertion,conditional_member=conditional_member,children=children[:],
        partial_contents=part==.Backing && !cleared && (known && state.rest!=0 || !known && !v.empty)})
    // A container may have been populated before it was assigned to a field.
    // Snapshot the members that survived to this assignment, with their own insertion evidence.
    if part==.Backing && known {
        for cell in state.cells {
            for stored,j in ([2]int{cell.key,cell.value}) {
                input,ok:=r.b.container_inputs[stored]
                if !ok {
                    input.static_storage=cell.static_key if j==0 else cell.static_value
                    if input.static_storage==0 { continue }
                }
                member:=Cleanup_Value{id=input.value,backing_borrow=input.borrow,static_storage=input.static_storage}
                component:=Memory_Field_Part.Key if j==0 else .Value if field.shape==.Map else .Element
                guard:=cleanup_and(&r.b.index.conditions,site.guard,cell.present)
                at:=site; at.guard=guard
                memory_note_field_write(r,slot,member,at,component,dest=dest,insertion=input.site,conditional_member=cell.present!=GUARD_TRUE,field_id=id)
            }
        }
    }
}

// Associate a nested store with its outer field only when the typed selector
// chain identifies it. A store through another Child belongs on Child's card.
memory_nested_field_write :: proc(r:^Cleanup_Reader,dest:^ast.Expr,write,leaf:int) {
    t:=&r.b.index.type_memory
    names:=make([dynamic]string,r.b.scratch)
    x:=dest
    for {
        sel,ok:=ast.unparen_expr(x).derived.(^ast.Selector_Expr); if !ok { break }
        append(&names,sel.field.name); x=sel.expr
    }
    if len(names)<2 { return }
    record:=r.values[r.names[name_of(x)]].value.members
    slice.reverse(names[:])
    parents:=make([dynamic]int,r.b.scratch)
    for name,i in names {
        field:=t.by_key[fmt.aprintf("%s.%s",record,name,allocator=r.b.scratch)]
        if field<=0 { return }
        if i==len(names)-1 { if field!=leaf { return }; break }
        record=t.fields[field-1].nested
        if record=="" { return }
        append(&parents,field-1)
    }
    for parent,i in parents { append(&t.fields[parent].nested_writes,Memory_Nested_Write{write,strings.join(names[i:],"." )}) }
}

memory_note_container_write :: proc(r:^Cleanup_Reader,n:^ast.Node,slot:int,label:string,v:Cleanup_Value,part:Memory_Field_Part,guard:Cleanup_Predicate) {
    if r.b.index.type_memory.by_slot[cleanup_inventory_slot(r.b.index,slot)]==0 { return }
    site:=memory_source_site(r,n,label,v.binding)
    site.guard=cleanup_and(&r.b.index.conditions,site.guard,guard)
    memory_note_field_write(r,slot,v,site,part,conditional_member=guard!=GUARD_TRUE)
}

memory_type_release_index :: proc(idx:^Cleanup_Index,work:mem.Allocator) {
    t:=&idx.type_memory
    allocs:=make(map[int]Cleanup_Site,work)
    for alloc in idx.allocations { allocs[alloc.value]=alloc.site }
    for &w in t.writes {
        if birth,ok:=allocs[w.value]; ok { w.fresh=memory_field_birth(birth,w.site) }
    }
    for release,i in idx.releases {
        if field:=t.by_slot[cleanup_inventory_slot(idx,release.slot)]; field!=0 {
            append(&t.fields[field-1].releases,i)
        }
    }
}

memory_field_birth :: proc(birth,write:Cleanup_Site)->bool {
    return birth.entry==write.entry && birth.guard==write.guard && birth.source.offset>=write.source.offset && birth.source.end_offset<=write.source.end_offset
}

memory_field_guard :: proc(idx:^Cleanup_Index,c:^Catalog,site:Cleanup_Site)->string {
    clauses:=make([dynamic]string,context.temp_allocator)
    for p:=site.path;p>0;p=idx.paths[p].parent {
        if test,ok:=idx.type_memory.conditions[p]; ok { append(&clauses,test.label) }
    }
    slice.reverse(clauses[:])
    if len(clauses)>0 { return strings.join(clauses[:]," and ",context.temp_allocator) }
    if name:=cleanup_guard_parameter(idx,c,site); name!="" { return name }
    return "conditional path" if site.guard!=GUARD_TRUE else ""
}

// Use the selected value as the origin of the query. A release observed for a
// declaration in another procedure is separately navigable and never supplies
// an endpoint for this instance without an allocation witness.
memory_field_evidence :: proc(q:^Evidence_Search,i:int) {
    idx:=q.e.index; result:=q.result
    if i<0 || i>=len(idx.type_memory.writes) { return }
    w:=idx.type_memory.writes[i]; q.warning_guard=w.site.guard
    result.stop=.Unknown_Origin
    frame:=0
    if w.cleared { result.stop=.Complete }
    else if w.static_storage!=0 {
        evidence_emit(q,{.Static_Storage,idx.static_storage[w.static_storage],0}); result.stop=.Complete
    } else if w.borrow!=0 {
        link:=idx.backing_borrows[w.borrow-1]
        if address,ok:=idx.async_stack[link.local]; ok { evidence_emit(q,{.Local_Storage,address.declaration,0}); result.stop=.Complete }
        else if site,ok:=idx.static_storage[link.storage]; ok { evidence_emit(q,{.Static_Storage,site,0}); result.stop=.Complete }
        else { frame=evidence_to_site(q,link.storage,w.site,false) }
        evidence_emit(q,{.Backing_Borrow,link.site,q.frames[frame].call})
    } else { frame=evidence_to_site(q,w.value,w.site,false) }
    if w.insertion.source.file!="" { evidence_emit(q,{.Container_Store,w.insertion,q.frames[frame].call}) }
    evidence_field_conditions(q,w.site)
    evidence_emit(q,{.Container_Store if w.insertion.source.file=="" && (w.part==.Key || w.part==.Value || w.part==.Element) else .Field_Store,w.site,q.frames[frame].call})
}

evidence_field_conditions :: proc(q:^Evidence_Search,site:Cleanup_Site) {
    idx:=q.e.index
    tests:=[dynamic]Cleanup_Site{}
    for p:=site.path;p>0;p=idx.paths[p].parent {
        if !evidence_charge(q) { return }
        if test,ok:=idx.type_memory.conditions[p]; ok { append(&tests,test) }
    }
    for i:=len(tests)-1;i>=0;i-=1 { evidence_emit(q,{.Condition,tests[i],0}) }
}

Memory_Field_Outcome :: struct { selection:Memory_Evidence_Selection, step:int }
Memory_Field_Alternatives :: struct { rows:[dynamic]Memory_Field_Outcome, limited:bool }

// Backward flow only nominates candidates. Publication requires the outcome's
// actual witness through this store, or an allocation born in this exact RHS.
memory_field_alternatives :: proc(e:^Memory_Evidence_Index,i:int)->Memory_Field_Alternatives {
    idx:=e.index; w:=idx.type_memory.writes[i]
    result:=Memory_Field_Alternatives{}
    result.rows.allocator=context.allocator
    if w.borrow!=0 || w.static_storage!=0 || w.cleared || w.value==0 { return result }
    scratch:mem.Dynamic_Arena
    mem.dynamic_arena_init(&scratch,runtime.heap_allocator(),runtime.heap_allocator()); defer mem.dynamic_arena_destroy(&scratch)
    context.allocator=mem.dynamic_arena_allocator(&scratch)
    queue:=make([dynamic]int); append(&queue,w.value)
    seen:=make(map[int]bool); seen[w.value]=true
    budget:=MEMORY_EVIDENCE_WORK_LIMIT*4
    member:=w.part==.Key || w.part==.Value || w.part==.Element
    // Key and value can originate at the same allocation expression and be
    // stored by the same statement. The call returning each operand matters.
    prefix:=Memory_Evidence{}
    if member {
        prefix=memory_evidence(e,{.Field_Write,i,0})
        budget-=prefix.work
        result.limited=prefix.stop==.Search_Limit
    }
    for head:=0;head<len(queue);head+=1 {
        value:=queue[head]
        observations:=e.observations[value]
        for ob in observations {
            if ob.kind!=.Allocation { continue }
            a:=idx.allocations[ob.index]
            direct:=a.value==w.value && memory_field_birth(a.site,w.site)
            for _,oi in e.overview.allocations[ob.index].outcomes {
                if budget<=0 { result.limited=true; return result }
                selection:=Memory_Evidence_Selection{.Outcome,ob.index,oi}
                path:=memory_evidence(e,selection,total_limit=budget)
                budget-=max(1,path.work); result.limited=result.limited || path.stop==.Search_Limit
                step:= -1; birth:= -1
                for s,j in path.steps {
                    if s.kind==.Allocation { birth=j }
                    if (s.kind==.Field_Store || s.kind==.Container_Store) && s.site.source==w.site.source &&
                       s.site.label==w.site.label && s.site.path==w.site.path && s.site.entry==w.site.entry { step=j; break }
                }
                if step>=0 && member && !direct {
                    check:=Evidence_Search{result=&Memory_Evidence{},budget=budget}
                    if prefix.allocation!=ob.index || !evidence_passes_store(&check,prefix.steps[:],path.steps[:],path.steps[step]) { step= -1 }
                    budget-=check.result.work; result.limited=result.limited || check.limited
                }
                if step<0 && direct { step=birth }
                if step>=0 { append(&result.rows,Memory_Field_Outcome{selection,step}) }
                delete(path.steps)
            }
        }
        if idx.fallback[value] || idx.shared[value] { continue }
        edges:=cleanup_edges(idx.backward,value)
        for arc in edges.arcs {
            edge:=cleanup_bound(edges,arc)
            budget-=1
            if budget<=0 { result.limited=true; return result }
            if edge.kind!=.Flow || seen[edge.to] { continue }
            seen[edge.to]=true; append(&queue,edge.to)
        }
    }
    return result
}
