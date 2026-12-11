package engine

import "core:fmt"
import "core:mem"
import "core:slice"
import "core:strings"
import ast "core:odin/ast"

// Dispatch support describes the allocator procedure. mem.resize additionally
// implements zero-size free and an allocate/copy/free fallback in the runtime.
Allocator_Op :: enum { Alloc, Free, Free_All, Resize, Resize_Non_Zeroed, Alloc_Non_Zeroed, Query_Features, Query_Info }
Allocator_Capability :: enum { Unknown, Supported, Unsupported, Conditional, No_Effect }
Allocator_Capabilities :: [Allocator_Op]Allocator_Capability
Allocator_Interface :: struct {
    kind:enum { Tracking, Custom, Opaque },
    site:Cleanup_Site,
    state,implementation:int,
    backing,internals,storage:int,
    configurations:[dynamic]Allocator_Configuration,
    parents,metadata:[dynamic]int, // feasible source identities for payload and ledger storage
    delegates:[Allocator_Op]int,
    mixed,ready,resolving,limited:bool,
    caps:Allocator_Capabilities,
    forwards:bit_set[Allocator_Op],
}
Allocator_Configuration :: struct { backing,internals:int, site:Cleanup_Site }
Allocator_Event_Kind :: enum { Init, Clear, Reset_Records, Destroy, Bulk, Record_Bad_Free, Other_Callback, Clear_Flag }
Allocator_Event :: struct { handle:int, kind:Allocator_Event_Kind, site:Cleanup_Site, flag:Cleanup_Predicate }
Allocator_Resize :: struct { allocator,old,result:int, site:Cleanup_Site, op:Allocator_Op, zero,fresh,in_place,grows,retains_old:bool, success:Cleanup_Predicate }

allocator_handle :: proc(idx:^Cleanup_Index,key:[2]int,site:Cleanup_Site)->(int,^Allocator_Interface) {
    if id:=idx.interface_ids[key]; id!=0 { return id,idx.interfaces[id] }
    id:=cleanup_id(idx); info:=new(Allocator_Interface)
    info.site=site; info.implementation= -1; info.state=key[1]
    idx.interface_ids[key]=id; idx.interfaces[id]=info
    return id,info
}
allocator_interface_call :: proc(name:string)->bool {
    switch name {
    case "core:mem.tracking_allocator","core:mem.tracking_allocator_init","core:mem.tracking_allocator_destroy",
         "core:mem.tracking_allocator_clear","core:mem.tracking_allocator_reset",
         "core:mem.resize","core:mem.resize_bytes","core:mem.resize_non_zeroed","core:mem.resize_bytes_non_zeroed",
         "base:runtime.mem_resize","base:runtime.non_zero_mem_resize": return true
    }
    return false
}
allocator_operation :: proc(r:^Cleanup_Reader,n:^ast.Call_Expr,name:string,args:[]Cleanup_Value,hint:string,extra:[]Cleanup_Value)->Cleanup_Value {
    idx:=r.b.index
    if !strings.has_prefix(name,"core:mem.tracking_allocator") { return allocator_resize(r,n,name,args,hint,extra) }
    factory:=name=="core:mem.tracking_allocator"
    pos:=cleanup_argument_index(n.args,"data" if factory else "t",0)
    if pos<0 { return {} }
    object:=args[pos].id; if object==0 { object=cleanup_id(idx) }
    site:=cleanup_site(r,n,strings.trim_prefix(source_slice(r.b.catalog.entries[r.entry].file,memory_argument(n.args[pos])),"&"))
    id,info:=allocator_handle(idx,{-1,object},site)
    info.kind=.Tracking
    if factory { return {id=id,allocator=true} }
    kind:=Allocator_Event_Kind.Init
    switch name {
    case "core:mem.tracking_allocator_init":
        backing:=0; metadata:=r.ambient
        if i:=cleanup_argument_index(n.args,"backing_allocator",1); i>=0 { backing=args[i].id }
        if i:=cleanup_argument_index(n.args,"internals_allocator",2); i>=0 { metadata=args[i].id }
        append(&info.configurations,Allocator_Configuration{backing,metadata,site})
        info.backing=backing; info.internals=metadata
    case "core:mem.tracking_allocator_destroy": kind=.Destroy
    case "core:mem.tracking_allocator_clear": kind=.Clear
    case "core:mem.tracking_allocator_reset": kind=.Reset_Records
    }
    append(&idx.allocator_events,Allocator_Event{handle=id,kind=kind,site=site})
    return {}
}

allocator_tracker_setting :: proc(r:^Cleanup_Reader,n:^ast.Stmt,receiver:Cleanup_Value,name:string,rhs:^ast.Expr,flag:Cleanup_Predicate) {
    idx:=r.b.index; id:=idx.interface_ids[{-1,receiver.id}]
    if id==0 { return }
    kind:=Allocator_Event_Kind.Clear_Flag
    if name=="bad_free_callback" {
        kind=.Record_Bad_Free if cleanup_reader_callee(r,rhs).api=="core:mem.tracking_allocator_bad_free_callback_add_to_array" else .Other_Callback
    }
    append(&idx.allocator_events,Allocator_Event{handle=id,kind=kind,site=cleanup_site(r,n,name),flag=flag})
}

allocator_resize :: proc(r:^Cleanup_Reader,n:^ast.Call_Expr,name:string,args:[]Cleanup_Value,hint:string,extra:[]Cleanup_Value)->Cleanup_Value {
    idx:=r.b.index; bytes:=strings.contains(name,"resize_bytes")
    pos:=cleanup_argument_index(n.args,"old_data" if bytes else "ptr",0)
    size:=cleanup_argument_index(n.args,"new_size",1 if bytes else 2)
    if pos<0 || size<0 { return {} }
    alloc:=r.ambient
    if i:=cleanup_argument_index(n.args,"allocator",3 if bytes else 4); i>=0 { alloc=args[i].id }
    returns_pointer:=!bytes && !strings.has_prefix(name,"base:runtime.")
    old:=args[pos]; storage:=borrow_storage(r,old)
    site:=cleanup_site(r,n,hint if hint!="" else source_slice(r.b.catalog.entries[r.entry].file,n.expr))
    ev:=Allocator_Resize{allocator=alloc,old=storage,site=site,op=.Resize_Non_Zeroed if strings.contains(name,"non_zero") else .Resize}
    ev.zero=args[size].integer.known && args[size].integer.value==0
    ev.fresh=name_of(ast.unparen_expr(memory_argument(n.args[pos])))=="nil"
    old_size:=cleanup_argument_index(n.args,"old_size",1) if !bytes else -1
    extent:=old.extent
    if !bytes { extent={}; if old_size>=0 { extent=args[old_size].integer } }
    ev.grows=extent.known && args[size].integer.known && args[size].integer.value>extent.value
    alignment:=cleanup_argument_index(n.args,"alignment",2 if bytes else 3)
    ev.in_place=old_size>=0 && args[size].integer.known && args[size].integer==args[old_size].integer &&
                alignment>=0 && args[alignment].integer==Loop_Integer{1,true}
    ev.success=cleanup_decision(&idx.conditions,cleanup_id(idx),GUARD_FALSE,GUARD_TRUE)
    if !ev.fresh && !ev.in_place { invalidation_snapshot(r,site) }
    if len(extra)>0 { err:=cleanup_id(idx); extra[0]={id=err}; idx.resize_errors[err]=ev.success }
    value:=old
    if ev.zero {
        if !ev.fresh { append(&idx.releases,Cleanup_Release{site=site,value=storage,allocator=alloc,guard=r.guard,argument=pos}) }
        value={}
    } else if ev.fresh {
        value={id=cleanup_id(idx),pointer=returns_pointer}
        allocated:=site; allocated.guard=cleanup_and(&idx.conditions,allocated.guard,ev.success)
        append(&idx.allocations,Cleanup_Allocation{allocated,alloc,value.id,false,false})
    } else {
        // A successful result tracks the logical allocation at its new
        // address. An alias captured before the call still names the old one.
        value.id=storage
        if !ev.in_place {
            value.id=cleanup_id(idx)
            cleanup_link(idx,storage,value.id,evidence=memory_record_evidence(r,n,.Result,site.label,old.binding))
            idx.resize_results[value.id]=len(idx.allocator_resizes)
        }
        value.backing=storage; value.backing_borrow=0; value.pointer=returns_pointer
        value.container_address=nil; value.alias_slot=0; value.alias_targets=nil
    }
    ev.result=value.id; append(&idx.allocator_resizes,ev)
    return value
}

allocator_literal :: proc(r:^Cleanup_Reader,n:^ast.Comp_Lit,typ,expected,hint:string)->(Cleanup_Value,bool) {
    identity:=expected
    if n.type!=nil { identity=cleanup_expr_type_identity(r.b,&r.b.catalog.entries[r.entry],n.type,r.when_scope) }
    if identity!=CLEANUP_ALLOCATOR_TYPE { return {},false }
    idx:=r.b.index; target:= -1; data,callable:=0,0
    actual:=Cleanup_Value{}; library:=""
    for elem,i in n.elems {
        expr:=elem; field:="procedure" if i==0 else "data"
        if f,ok:=elem.derived.(^ast.Field_Value); ok { expr=f.value; field=name_of(f.field) }
        v:=cleanup_expr(r,expr)
        if field=="data" {
            actual=v; data=v.alias_slot if v.alias_slot!=0 && v.stack_slot!=0 else v.id
            if data==0 && name_of(ast.unparen_expr(expr))!="nil" { data=cleanup_id(idx) }
        }
        if field=="procedure" {
            callable=v.id
            if t,ok:=idx.proc_objects[v.id]; ok { target=t }
            library=cleanup_reader_callee(r,expr).api
        }
    }
    site:=cleanup_site(r,n,hint if hint!="" else typ)
    if library=="core:mem.tracking_allocator_proc" && actual.id!=0 {
        id,info:=allocator_handle(idx,{-1,actual.id},site); info.kind=.Tracking
        return {id=id,allocator=true},true
    }
    if library=="base:runtime.heap_allocator_proc" && data==0 { return {id=idx.heap_allocator,allocator=true},true }
    if callable==0 { callable=cleanup_id(idx) }
    id,info:=allocator_handle(idx,{callable,data},site)
    info.kind=.Opaque
    if library=="base:runtime.heap_allocator_proc" {
        info.kind=.Custom; info.backing=idx.heap_allocator
        for op in Allocator_Op { info.forwards+={op}; info.delegates[op]=info.backing }
    }
    if target>=0 {
        info.kind=.Custom; info.implementation=target
        allocator_infer_procedure(r,&r.b.catalog.entries[target],info,actual)
    }
    return {id=id,allocator=true},true
}

allocator_mode :: proc(x:^ast.Expr)->(Allocator_Op,bool) {
    if x!=nil { if f,ok:=x.derived.(^ast.Implicit_Selector_Expr); ok {
        for mode in Allocator_Op { if f.field.name==fmt.tprintf("%v",mode) { return mode,true } }
    } }
    return {},false
}

// Interpret only terminating, source-visible dispatch arms. Calls must
// forward the original ABI arguments in order before they confer capabilities.
Allocator_Delegate :: struct { name,record:string, direct:int }
allocator_source_arm :: proc(r:^Cleanup_Reader,e:^Catalog_Entry,stmts:[]^ast.Stmt,op:Allocator_Op,actual:Cleanup_Value,local:=Allocator_Delegate{})->(Allocator_Capability,int) {
    local:=local
    for stmt in stmts {
        #partial switch n in stmt.derived {
        case ^ast.Value_Decl:
            if len(n.names)!=1 || len(n.values)!=1 { return .Unknown,0 }
            expr:=ast.unparen_expr(n.values[0])
            typ,operand:^ast.Expr
            #partial switch cast_expr in expr.derived {
            case ^ast.Type_Cast: typ=cast_expr.type; operand=cast_expr.expr
            case ^ast.Call_Expr:
                if len(cast_expr.args)==1 { typ=ast.unparen_expr(cast_expr.expr); operand=cast_expr.args[0] }
            }
            if typ==nil || name_of(operand)!=e.params[0].name { return .Unknown,0 }
            ptr,ok:=typ.derived.(^ast.Pointer_Type); if !ok { return .Unknown,0 }
            local={name=name_of(n.names[0])}
            for param in e.params { if param.name==local.name { return .Unknown,0 } }
            t:=source_slice(e.file,ptr.elem)
            if cleanup_expr_type_identity(r.b,e,ptr.elem)==CLEANUP_ALLOCATOR_TYPE && actual.alias_slot!=0 {
                binding:=r.values[actual.alias_slot]; local.direct=binding.value.id
            }
            if key:=cleanup_type_key(r.b,e,t); r.b.owns[key] && key==actual.members { local.record=key }
        case ^ast.Return_Stmt:
            if len(n.results)==2 && name_of(n.results[0])=="nil" {
                if err,ok:=n.results[1].derived.(^ast.Implicit_Selector_Expr); ok && err.field.name=="Mode_Not_Implemented" { return .Unsupported,0 }
                if name_of(n.results[1])=="nil" { return .No_Effect,0 }
            }
            if len(n.results)!=1 { return .Unknown,0 }
            call,ok:=n.results[0].derived.(^ast.Call_Expr); if !ok || len(call.args)!=len(e.params) { return .Unknown,0 }
            callee,selected:=call.expr.derived.(^ast.Selector_Expr); if !selected { return .Unknown,0 }
            for i in 1..<len(call.args) { if name_of(call.args[i])!=e.params[i].name { return .Unknown,0 } }
            imports:=r.b.imports[e.file]
            if callee.field.name=="heap_allocator_proc" && imports[name_of(callee.expr)]=="base:runtime" &&
               name_of(call.args[0])==e.params[0].name { return .Unknown,r.b.index.heap_allocator }
            if callee.field.name!="procedure" { return .Unknown,0 }
            data,field:=call.args[0].derived.(^ast.Selector_Expr)
            if !field || data.field.name!="data" || source_slice(e.file,data.expr)!=source_slice(e.file,callee.expr) { return .Unknown,0 }
            if name_of(callee.expr)==local.name && local.direct!=0 { return .Unknown,local.direct }
            if receiver,ok:=callee.expr.derived.(^ast.Selector_Expr); ok && local.record!="" && name_of(receiver.expr)==local.name {
                field_name:=receiver.field.name
                if r.b.field_identities[cat(local.record,".",field_name)]==CLEANUP_ALLOCATOR_TYPE {
                    node:=cleanup_field_node(r,actual.id,local.record,field_name,false)
                    return .Unknown,cleanup_callable_field(r,actual,field_name,node)
                }
            }
            return .Unknown,0
        case ^ast.Switch_Stmt:
            if n.init!=nil || name_of(n.cond)!=e.params[1].name { return .Unknown,0 }
            block,ok:=n.body.derived.(^ast.Block_Stmt); if !ok { return .Unknown,0 }
            fallback:^ast.Case_Clause
            for arm in block.stmts {
                clause,valid:=arm.derived.(^ast.Case_Clause); if !valid { return .Unknown,0 }
                if len(clause.list)==0 { fallback=clause; continue }
                for test in clause.list {
                    mode,valid:=allocator_mode(test); if !valid { return .Unknown,0 }
                    if mode==op { return allocator_source_arm(r,e,clause.body,op,actual,local) }
                }
            }
            if fallback!=nil { return allocator_source_arm(r,e,fallback.body,op,actual,local) }
        case: return .Unknown,0
        }
    }
    return .Unknown,0
}
allocator_infer_procedure :: proc(r:^Cleanup_Reader,e:^Catalog_Entry,info:^Allocator_Interface,actual:Cleanup_Value) {
    if e.body==nil || len(e.params)!=7 { return }
    body,ok:=e.body.derived.(^ast.Block_Stmt); if !ok { return }
    for op in Allocator_Op {
        cap,backing:=allocator_source_arm(r,e,body.stmts,op,actual)
        info.caps[op]=cap
        if backing!=0 {
            info.forwards+={op}; info.delegates[op]=backing
            if op==.Alloc { info.backing=backing }
        }
    }
}

allocator_identity :: proc(idx:^Cleanup_Index,id:int)->int {
    if root:=idx.allocator_roots[id]; root>0 { return root }
    return id
}
allocator_storage :: proc(idx:^Cleanup_Index,id:int)->int {
    root:=allocator_identity(idx,id)
    if info:=idx.interfaces[root]; info!=nil && info.storage!=0 { return info.storage }
    return root if root in idx.interfaces else id
}
allocator_native_caps :: proc(idx:^Cleanup_Index,id:int)->Allocator_Capabilities {
    caps:Allocator_Capabilities
    if id==idx.heap_allocator {
        for &c in caps { c=.Supported }; caps[.Free_All]=.Unsupported; caps[.Query_Info]=.Unsupported
    } else if domain,ok:=idx.boundary_domains[id]; ok {
        caps[.Alloc]=.Supported; caps[.Free]=.Supported
        if domain=="SDL memory" { caps[.Resize]=.Supported }
    } else if idx.arena_values[id] || cleanup_native_temp(idx,id) {
        caps[.Alloc]=.Supported; caps[.Free_All]=.Supported
        mode:=idx.individual_free[id]
        caps[.Free]=.Unsupported if mode==.Bulk_Only else .Conditional if mode==.Order_Dependent else .Supported if mode==.Individual else .Unknown
        factory:=idx.allocator_factories[id]
        if cleanup_native_temp(idx,id) { factory="base:runtime.arena_allocator"; caps[.Free]=.Unsupported }
        switch factory {
        case "core:mem.arena_allocator","core:mem.dynamic_arena_allocator","core:mem/virtual.arena_allocator","base:runtime.arena_allocator",
             "core:mem.buddy_allocator","core:mem.scratch_allocator","core:mem.stack_allocator","core:mem.small_stack_allocator",
             "core:mem.rollback_stack_allocator","core:mem.arena_alloc_bytes","core:mem.dynamic_arena_alloc_bytes",
             "core:mem/virtual.arena_alloc","base:runtime.arena_alloc":
            caps[.Query_Features]=.Supported
            caps[.Query_Info]=.Supported if factory=="core:mem.dynamic_arena_allocator" || factory=="core:mem.dynamic_arena_alloc_bytes" || factory=="core:mem.buddy_allocator" else .Unsupported
            caps[.Resize]=.Supported; caps[.Resize_Non_Zeroed]=.Supported; caps[.Alloc_Non_Zeroed]=.Supported
        }
    }
    return caps
}

allocator_resolve_capabilities :: proc(idx:^Cleanup_Index,id:int,depth:int)->Allocator_Capabilities {
    info:=idx.interfaces[id]
    if info==nil { return allocator_native_caps(idx,id) }
    if info.ready { return info.caps }
    if depth>=32 || info.resolving { info.limited=true; return {} }
    info.resolving=true
    for op in Allocator_Op {
        if info.kind!=.Tracking && op not_in info.forwards { continue }
        parents:=info.parents[:]
        if info.kind==.Custom { parents=allocator_candidates(idx,info.delegates[op]) }
        merged:=Allocator_Capability.Unknown
        for parent,i in parents {
            caps:=allocator_resolve_capabilities(idx,parent,depth+1)
            if i==0 { merged=caps[op] }
            else if merged!=caps[op] {
                merged=.Unknown if merged==.Unknown || caps[op]==.Unknown else .Conditional
            }
        }
        info.caps[op]=merged
    }
    if info.kind==.Tracking { info.caps[.Query_Info]=.Supported }
    if info.kind==.Custom && .Alloc in info.forwards && .Free in info.forwards &&
       allocator_identity(idx,info.delegates[.Free])!=allocator_identity(idx,info.delegates[.Alloc]) &&
       info.caps[.Free]==.Supported {
        // Separate allocator states need not accept each other's allocations.
        info.caps[.Free]=.Conditional
    }
    for parent,i in info.parents {
        storage:=allocator_storage(idx,parent)
        if i>0 && storage!=info.storage { info.storage=0; break }
        info.storage=storage
    }
    info.resolving=false; info.ready=true
    return info.caps
}

allocator_candidates :: proc(idx:^Cleanup_Index,id:int)->[]int {
    roots:=idx.allocator_alternatives[id]
    if len(roots)>0 { return roots[:] }
    // An open input remains a distinct source of unknown operations.
    append(&roots,allocator_identity(idx,id)); idx.allocator_alternatives[id]=roots
    return roots[:]
}

allocator_add_candidates :: proc(idx:^Cleanup_Index,ids:^[dynamic]int,operand:int) {
    for id in allocator_candidates(idx,operand) {
        if !slice.contains(ids[:],id) { append(ids,id) }
    }
}

// A tracker pointer crosses a synchronous call just like an allocator value.
// Mirror the argument edge on its handle, preserving the call token. Bind
// the initializer's backing and metadata using that very same invocation.
allocator_tracker_arguments :: proc(b:^Cleanup_Builder) {
    idx:=b.index
    Link :: struct { receiver,call:int }
    targets:=make(map[int][dynamic]Link,b.scratch)
    queue:=make([dynamic]int,b.scratch)
    for id,info in idx.interfaces { if info.kind==.Tracking { append(&queue,id) } }
    // This queue allocates new handles. Its order also affects which
    // projected events fit within the existing propagation budget.
    slice.sort(queue[:])
    seen:=make(map[int]bool,b.scratch)
    for head:=0;head<len(queue);head+=1 {
        id:=queue[head]; if seen[id] { continue }; seen[id]=true
        info:=idx.interfaces[id]
        incoming:=cleanup_edges(idx.backward,info.state)
        for arc in incoming.arcs {
            edge:=cleanup_bound(incoming,arc)
            if edge.call>=0 || edge.kind!=.Flow { continue }
            call:= -edge.call; site:=idx.call_sites[call]
            calls:=idx.entry_calls[site.entry]; callees:=idx.call_targets[call]
            if !slice.contains(calls[:],call) || !slice.contains(callees[:],info.site.entry) { continue }
            if edge.evidence>0 { site.label=strings.trim_prefix(idx.evidence[edge.evidence-1].site.label,"&") }
            receiver,parent:=allocator_handle(idx,{-1,edge.to},site)
            if receiver==id { continue }
            parent.kind=.Tracking
            link:=Link{receiver,call}; links:=targets[id]; if slice.contains(links[:],link) { continue }
            append(&links,link); targets[id]=links
            cleanup_link(idx,receiver,id,call,evidence=edge.evidence)
            append(&queue,receiver)
        }
    }
    if len(targets)==0 { return }
    argument :: proc(idx:^Cleanup_Index,formal,call:int)->int {
        incoming:=cleanup_edges(idx.backward,formal)
        for arc in incoming.arcs { edge:=cleanup_bound(incoming,arc); if edge.call== -call && edge.kind==.Flow { return edge.to } }
        return formal
    }
    memo:=make(map[Cleanup_Predicate]Cleanup_Predicate,b.scratch)
    Work :: struct { handle,backing,internals,depth:int, kind:Allocator_Event_Kind, flag:Cleanup_Predicate, site:Cleanup_Site }
    pending:=make([dynamic]Work,b.scratch)
    clear(&queue)
    for id in targets { append(&queue,id) }
    slice.sort(queue[:])
    for id in queue {
        for cfg in idx.interfaces[id].configurations { append(&pending,Work{handle=id,backing=cfg.backing,internals=cfg.internals,kind=.Init,site=cfg.site}) }
        for ev in idx.allocator_events { if ev.handle==id && ev.kind!=.Init {
            append(&pending,Work{handle=id,kind=ev.kind,flag=ev.flag,site=ev.site})
        } }
    }
    for head:=0;head<len(pending);head+=1 {
        w:=pending[head]
        if w.depth>=16 || head>=8192 { idx.allocator_limited=true; break }
        outgoing:=targets[w.handle]
        for link in outgoing {
            site:=idx.call_sites[link.call]; clear(&memo)
            site.guard=cleanup_and(&idx.conditions,site.guard,cleanup_substitute_guard(b,w.site.guard,link.call,&memo))
            projected:=Work{handle=link.receiver,kind=w.kind,site=site,depth=w.depth+1,
                flag=cleanup_substitute_guard(b,w.flag,link.call,&memo),
                backing=argument(idx,w.backing,link.call),internals=argument(idx,w.internals,link.call)}
            if link.receiver in targets { append(&pending,projected); continue }
            if w.kind==.Init { append(&idx.interfaces[link.receiver].configurations,Allocator_Configuration{projected.backing,projected.internals,site}) }
            append(&idx.allocator_events,Allocator_Event{link.receiver,w.kind,site,projected.flag})
        }
    }
    // Formal handles have incoming allocator edges; seeding them as independent
    // allocators as well would add an unbound result to each known caller.
    if !idx.allocator_limited { for id in targets { delete_key(&idx.interfaces,id) } }
}

allocator_growth_retains_bytes :: proc(idx:^Cleanup_Index,handle:int,op:Allocator_Op)->bool {
    id:=allocator_identity(idx,handle)
    // A unique forwarding chain has at most one hop per interface,
    // followed by the native allocator. Any further hop repeats a handle.
    for _ in 0..=len(idx.interfaces) {
        info:=idx.interfaces[id]
        if info==nil {
            if cleanup_native_temp(idx,id) { return true }
            switch idx.allocator_factories[id] {
            case "core:mem.arena_allocator","core:mem.dynamic_arena_allocator","core:mem/virtual.arena_allocator",
                 "base:runtime.arena_allocator","base:runtime.default_temp_allocator","core:mem.arena_alloc_bytes",
                 "core:mem.dynamic_arena_alloc_bytes","core:mem/virtual.arena_alloc","base:runtime.arena_alloc": return true
            }
            return false
        }
        if info.kind==.Tracking && len(info.parents)==1 { id=info.parents[0]; continue }
        if info.kind==.Custom && op in info.forwards { id=allocator_identity(idx,info.delegates[op]); continue }
        return false
    }
    return false
}
allocator_resolve_interfaces :: proc(idx:^Cleanup_Index) {
    opaque:=make(map[int]bool)
    if len(idx.opaque_allocator_candidates)>0 {
        for record in idx.indirect { if record.possible_external { opaque[record.call]=true } }
    }
    for call in idx.opaque_allocator_candidates {
        if len(idx.call_targets[call])>0 && !opaque[call] && !idx.points_limited { continue }
        info:=new(Allocator_Interface)
        info^={kind=.Opaque,site=idx.call_sites[call],implementation= -1}
        idx.interfaces[call]=info
    }
    if len(idx.interfaces)==0 && len(idx.allocator_resizes)==0 { return }
    // Ordinary value flow identifies copied handles. Backing edges stay out
    // of that graph: two tracking maps over the same heap accept different pointers.
    needed:=[dynamic]int{}
    tracked_inputs:=make(map[int]bool)
    for _,info in idx.interfaces {
        for cfg in info.configurations { tracked_inputs[cfg.backing]=true; tracked_inputs[cfg.internals]=true }
        if info.kind==.Custom { for op in info.forwards { tracked_inputs[info.delegates[op]]=true } }
    }
    for id in tracked_inputs { append(&needed,id) }
    for a in idx.allocations { append(&needed,a.arena) }
    for r in idx.resets { append(&needed,r.arena) }
    for r in idx.releases { append(&needed,r.allocator) }
    for ev in idx.allocator_resizes { append(&needed,ev.allocator) }
    // An ambient allocator at a public entry can be supplied by the caller.
    // Its default is the heap, but its effective modes are an open contract.
    idx.external_backing_context=cleanup_named(idx,"#external-allocator-context")
    relevant:=memory_graph_slice(idx.backward,needed[:],idx.next)
    seeds:=make(map[int]int)
    for id in idx.boundary_domains { seeds[id]=id }
    seeds[idx.heap_allocator]=idx.heap_allocator
    for id in idx.ambients { if len(cleanup_edges(idx.backward,id).arcs)==0 { seeds[id]=idx.external_backing_context } }
    for id in idx.arena_values { seeds[id]=id }
    for id in idx.interfaces { seeds[id]=id }
    seeds[idx.temp_allocator]=idx.temp_allocator
    for id in idx.thread_temps { seeds[id]=id }
    callers:=memory_callers(idx)
    for id,param in idx.allocator_parameters { if param.site.entry not_in callers { seeds[id]=id } }
    origins:=make(map[int][dynamic]int)
    for id,root in seeds { group:=origins[root]; append(&group,cleanup_fact(id,0)); origins[root]=group }
    search:=Cleanup_Search{index=idx}
    transfers:=Cleanup_Transfers{index=idx,family=.Interfaces,relevant=relevant}
    // Preserve the same allocator alternatives and work order on every
    // invocation, including when several ambient seeds share one root.
    roots:=[dynamic]int{}
    for root in origins { append(&roots,root) }
    slice.sort(roots[:])
    for root in roots {
        inputs:=origins[root]
        slice.sort(inputs[:])
        reach:=cleanup_transfer_flow(&transfers,&search,inputs[:])
        for fact in reach {
            if fact%CLEANUP_LAYERS!=0 { continue }
            value:=cleanup_fact_value(fact); previous:=idx.allocator_roots[value]
            idx.allocator_roots[value]=root if previous==0 || previous==root else -1
            if tracked_inputs[value] {
                roots:=idx.allocator_alternatives[value]; append(&roots,root); idx.allocator_alternatives[value]=roots
            }
        }
        delete(reach)
        if search.limited {
            idx.allocator_limited=true; clear(&idx.allocator_roots); clear(&idx.allocator_alternatives); break
        }
    }
    cleanup_transfer_destroy(&transfers)
    for _,info in idx.interfaces {
        if info.kind==.Tracking {
            for cfg in info.configurations {
                allocator_add_candidates(idx,&info.parents,cfg.backing)
                allocator_add_candidates(idx,&info.metadata,cfg.internals)
            }
        } else if info.backing!=0 { allocator_add_candidates(idx,&info.parents,info.backing) }
        info.backing=info.parents[0] if len(info.parents)==1 else 0
        info.internals=info.metadata[0] if len(info.metadata)==1 else 0
        info.mixed=len(info.parents)>1
    }
    // Recursive resolution memoizes results and enforces a depth limit.
    handles:=[dynamic]int{}
    for id in idx.interfaces { append(&handles,id) }
    slice.sort(handles[:])
    for id in handles {
        caps:=allocator_resolve_capabilities(idx,id,0)
        idx.individual_free[id]=allocator_free_mode(caps[.Free]); idx.allocator_limited=idx.allocator_limited || idx.interfaces[id].limited
    }
    // Keep the attempt in the allocator details. Both allocation modes must
    // be impossible before removing a site whose caller selects the mode.
    live:=0
    for allocation in idx.allocations {
        id:=allocator_identity(idx,allocation.arena); info:=idx.interfaces[id]
        if info!=nil && allocator_cannot_allocate(info.caps[.Alloc]) && allocator_cannot_allocate(info.caps[.Alloc_Non_Zeroed]) {
            attempts:=idx.failed_allocator_requests[id]; append(&attempts,allocation.site); idx.failed_allocator_requests[id]=attempts
            continue
        }
        idx.allocations[live]=allocation; live+=1
    }
    resize(&idx.allocations,live)
    for i:=len(idx.resets)-1;i>=0;i-=1 {
        reset:=&idx.resets[i]; if !reset.allocator_cleanup { continue }
        id:=allocator_identity(idx,reset.arena); info:=idx.interfaces[id]; if info==nil { continue }
        append(&idx.allocator_events,Allocator_Event{handle=id,kind=.Bulk,site=reset.site})
        cap:=info.caps[.Free_All]
        if cap==.Unsupported || cap==.No_Effect { unordered_remove(&idx.resets,i); continue }
        if cap!=.Supported { reset.conditional_guard=true; reset.site.guard=cleanup_and(&idx.conditions,reset.site.guard,GUARD_UNKNOWN) }
        reset.requested=reset.arena; reset.arena=allocator_storage(idx,id)
    }
    for &ev in idx.allocator_resizes {
        if ev.zero || ev.fresh || ev.in_place || ev.old==0 { continue }
        if ev.grows && allocator_growth_retains_bytes(idx,ev.allocator,ev.op) { ev.retains_old=true; continue }
        id:=allocator_identity(idx,ev.allocator); caps:=allocator_native_caps(idx,id)
        if info:=idx.interfaces[id]; info!=nil { caps=info.caps }
        // On Mode_Not_Implemented, runtime may allocate, copy, then free.
        alloc_op:=Allocator_Op.Alloc_Non_Zeroed if ev.op==.Resize_Non_Zeroed else .Alloc
        if caps[ev.op]==.No_Effect || caps[ev.op]==.Unsupported &&
           (caps[alloc_op]==.Unsupported || caps[alloc_op]==.No_Effect || caps[.Free]==.Unsupported || caps[.Free]==.No_Effect) { continue }
        site:=ev.site; site.guard=cleanup_and(&idx.conditions,site.guard,ev.success)
        moves:=idx.backing_moves[ev.old]; append(&moves,site); idx.backing_moves[ev.old]=moves
    }
}
allocator_cannot_allocate :: proc(c:Allocator_Capability)->bool { return c==.Unsupported || c==.No_Effect }

allocator_free_mode :: proc(c:Allocator_Capability)->Cleanup_Free_Mode {
    switch c {
    case .Supported: return .Individual
    case .Conditional: return .Order_Dependent
    case .Unsupported,.No_Effect: return .Bulk_Only
    case .Unknown: return .Unspecified
    }
    return .Unspecified
}

Allocator_Release_Route :: enum { Normal, Wrong_Handle, Bypassed, Forgotten, Possibly_Forgotten, Resize_Result, Resize_Uncertain }
// Which ledgers participate when a handle dispatches to its backing chain?
allocator_chain_contains :: proc(o:^Memory_Overview,head,member:int)->bool {
    id:=head
    for depth:=0;id>=0 && depth<len(o.allocators);depth+=1 {
        if id==member { return true }
        id=o.allocators[id].backing_allocator
    }
    return false
}
allocator_clear_flag :: proc(idx:^Cleanup_Index,g:Memory_Allocator,reset:Cleanup_Site)->Cleanup_Predicate {
    flag:=GUARD_UNKNOWN
    if g.interface!=nil && g.interface.kind==.Tracking && g.backing_allocator>=0 {
        // The standard heap and arena procedures answer Query_Features.
        // A custom procedure's returned feature bits are not inferred from its modes.
        parent:=g.interface.backing
        if parent==idx.heap_allocator { flag=GUARD_FALSE }
        else if idx.arena_values[parent] || idx.interfaces[parent]!=nil && idx.interfaces[parent].kind==.Tracking && idx.interfaces[parent].caps[.Query_Features]==.Supported { flag=GUARD_TRUE }
    }
    for ev in idx.allocator_events {
        if ev.handle!=g.identity || ev.kind!=.Clear_Flag || !memory_runs_after(idx,ev.site,reset) { continue }
        guard:=ev.site.guard
        flag=cleanup_or(&idx.conditions,cleanup_and(&idx.conditions,guard,ev.flag),cleanup_and(&idx.conditions,-guard,flag))
    }
    return flag
}
allocator_record_effect :: proc(idx:^Cleanup_Index,o:^Memory_Overview,owner:int,registered:Cleanup_Site,r:Cleanup_Release,route:Allocator_Release_Route,prior:Memory_Release_Effect)->(Allocator_Release_Route,Memory_Release_Effect) {
    forgotten:=GUARD_FALSE
    for ev in idx.allocator_events {
        if ev.kind!=.Clear && ev.kind!=.Reset_Records && ev.kind!=.Destroy && ev.kind!=.Bulk { continue }
        if !memory_runs_after(idx,registered,ev.site) || !memory_runs_after(idx,ev.site,r.site) { continue }
        which:= -1
        for item,i in o.allocators { if item.identity==ev.handle { which=i; break } }
        if which<0 { continue }
        guard:=ev.site.guard
        if ev.kind==.Bulk {
            sender:=o.allocators[which]
            if sender.caps[.Free_All]==.Unsupported || sender.caps[.Free_All]==.No_Effect { continue }
            flags:=GUARD_FALSE
            for tracker,i in o.allocators {
                if tracker.interface==nil || tracker.interface.kind!=.Tracking { continue }
                if allocator_chain_contains(o,which,i) && allocator_chain_contains(o,owner,i) {
                    flags=cleanup_or(&idx.conditions,flags,allocator_clear_flag(idx,tracker,ev.site))
                }
            }
            guard=cleanup_and(&idx.conditions,guard,flags)
            if sender.caps[.Free_All]!=.Supported { guard=cleanup_and(&idx.conditions,guard,GUARD_UNKNOWN) }
        } else if !allocator_chain_contains(o,owner,which) { continue }
        forgotten=cleanup_or(&idx.conditions,forgotten,guard)
    }
    if cleanup_and(&idx.conditions,r.guard,forgotten)!=GUARD_FALSE {
        if cleanup_and(&idx.conditions,r.guard,-forgotten)==GUARD_FALSE { return .Forgotten,.Rejected }
        return .Possibly_Forgotten,.Rejected if prior==.Rejected else .Possible
    }
    return route,prior
}
allocator_release_route :: proc(idx:^Cleanup_Index,o:^Memory_Overview,r:Cleanup_Release,owner,actual:int,prior:Memory_Release_Effect)->(Allocator_Release_Route,Memory_Release_Effect) {
    if owner<0 || len(idx.interfaces)==0 { return .Normal,prior }
    a:=o.allocators[owner]; actual:=actual
    if a.interface==nil && (actual<0 || o.allocators[actual].interface==nil) { return .Normal,prior }
    // Dynamic arrays and maps dispatch through their descriptor's handle.
    for ai in a.allocations {
        alloc:=idx.allocations[ai]
        if alloc.value==r.value && alloc.owns_allocator { actual=owner; break }
    }
    if actual<0 { return .Normal,prior }
    g:=o.allocators[actual]
    if ri,resized:=idx.resize_results[r.value]; resized {
        resize:=idx.allocator_resizes[ri]
        resize_id:=allocator_identity(idx,resize.allocator)
        dispatch:=idx.interfaces[resize_id]
        if dispatch!=nil && dispatch.kind==.Tracking && resize_id!=a.identity {
            // The tracker checks membership on Free. Resize forwards the old
            // pointer, then registers the successful returned address.
            if actual==owner || g.identity==resize_id {
                if g.identity!=resize_id || dispatch.storage==0 || dispatch.storage!=allocator_storage(idx,a.identity) {
                    return .Resize_Uncertain,.Possible
                }
                if g.caps[.Free]==.Supported { return allocator_record_effect(idx,o,actual,resize.site,r,.Resize_Result,.Effective) }
                if g.caps[.Free]==.Unsupported || g.caps[.Free]==.No_Effect { return .Resize_Result,.Rejected }
                return .Resize_Uncertain,.Possible
            }
        }
    }
    if actual!=owner {
        bypass:=allocator_chain_contains(o,a.backing_allocator,actual)
        if !bypass && g.interface!=nil && g.interface.kind==.Tracking {
            if g.interface.mixed || idx.allocator_limited || a.kind==.Caller && (a.interface==nil || a.interface.kind==.Opaque) { return .Normal,.Possible }
            return .Wrong_Handle,.Mismatch
        }
        if bypass && a.interface!=nil && a.interface.kind==.Tracking {
            cap:=g.caps[.Free]
            effect:=Memory_Release_Effect.Possible
            if cap==.Supported && allocator_identity(idx,r.allocator)!=idx.external_backing_context { effect=.Effective }
            if cap==.Unsupported || cap==.No_Effect { effect=.Rejected }
            if g.interface!=nil && g.interface.kind==.Tracking {
                for ai in a.allocations {
                    alloc:=idx.allocations[ai]
                    if alloc.value==r.value { return allocator_record_effect(idx,o,actual,alloc.site,r,.Bypassed,effect) }
                }
            }
            return .Bypassed,effect
        }
        return .Normal,prior
    }
    if a.interface==nil || a.interface.kind!=.Tracking { return .Normal,prior }
    for ai in a.allocations {
        alloc:=idx.allocations[ai]
        if alloc.value==r.value { return allocator_record_effect(idx,o,owner,alloc.site,r,.Normal,prior) }
    }
    return .Normal,prior
}

// Map capacity and diagnostic-array capacity belong to the internals
// allocator. Inserting a tracking entry may grow a map, but init and clear
// alone allocate no backing. Retain the causing operations as source sites.
Allocator_Bookkeeping :: struct {
    wrapper,funding:int,
    field:string,
    growth,destroy:[dynamic]Cleanup_Site,
    resets:[dynamic]int,
    destroy_effect:Allocator_Capability,
}
allocator_bookkeeping :: proc(idx:^Cleanup_Index,o:^Memory_Overview,out:mem.Allocator) {
    o.bookkeeping.allocator=out
    for a,i in o.allocators {
        if a.interface==nil || a.interface.kind!=.Tracking { continue }
        for field in ([2]string{"allocation_map","bad_free_array"}) {
            row:=Allocator_Bookkeeping{wrapper=i,funding=a.internals_allocator,field=field}
            row.growth.allocator=out; row.destroy.allocator=out
            if row.funding>=0 { row.destroy_effect=o.allocators[row.funding].caps[.Free] }
            for ev in idx.allocator_events { if ev.handle==a.identity && ev.kind==.Destroy { append(&row.destroy,ev.site) } }
            if field=="allocation_map" {
                for from,j in o.allocators {
                    if !allocator_chain_contains(o,j,i) { continue }
                    for ai in from.allocations { append(&row.growth,idx.allocations[ai].site) }
                    for ev in idx.allocator_resizes {
                        if !ev.zero && !ev.fresh && !ev.in_place && allocator_identity(idx,ev.allocator)==from.identity { append(&row.growth,ev.site) }
                    }
                }
            } else {
                for rel,ri in idx.releases {
                    route:=o.release_routes[ri]
                    if route!=.Wrong_Handle && route!=.Forgotten && route!=.Possibly_Forgotten { continue }
                    if allocator_identity(idx,rel.allocator)!=a.identity { continue }
                    enabled:=false
                    for ev in idx.allocator_events {
                        if ev.handle!=a.identity || !memory_runs_after(idx,ev.site,rel.site) { continue }
                        if ev.kind==.Record_Bad_Free { enabled=true }
                        else if (ev.kind==.Other_Callback || ev.kind==.Init) && cleanup_dominates(idx,ev.site.path,rel.site.path) { enabled=false }
                    }
                    if enabled { append(&row.growth,rel.site) }
                }
            }
            append(&o.bookkeeping,row)
        }
    }
    // Allocating capacity with another tracker also inserts into that
    // tracker's map. Propagate the originating site once per ledger.
    Pending :: struct { row:int, site:Cleanup_Site }
    pending:=make([dynamic]Pending); seen:=make(map[Pending]bool)
    for ledger,i in o.bookkeeping { for site in ledger.growth {
        item:=Pending{i,site}; append(&pending,item); seen[item]=true
    } }
    for head:=0;head<len(pending);head+=1 {
        item:=pending[head]; funding:=o.bookkeeping[item.row].funding
        if funding<0 { continue }
        for &ledger,i in o.bookkeeping {
            if ledger.field!="allocation_map" || !allocator_chain_contains(o,funding,ledger.wrapper) { continue }
            next:=Pending{i,item.site}; if seen[next] { continue }
            seen[next]=true; append(&pending,next); append(&ledger.growth,item.site)
        }
    }
    for &ledger in o.bookkeeping {
        if ledger.funding<0 { continue }
        ledger.resets.allocator=out
        for ri in o.allocators[ledger.funding].resets {
            reset:=idx.resets[ri]
            for growth in ledger.growth {
                if growth.entry!=reset.site.entry || memory_runs_after(idx,growth,reset.site) && (!reset.scoped || growth.order>reset.since) {
                    append(&ledger.resets,ri); break
                }
            }
        }
    }
}

allocator_capability_text :: proc(cap:Allocator_Capability)->string {
    switch cap {
    case .Unknown: return "unknown"
    case .Supported: return "supported"
    case .Unsupported: return "unsupported"
    case .No_Effect: return "returns successfully without changing storage"
    case .Conditional: return "depends on allocation order or runtime state"
    }
    return ""
}
