package engine

import "core:fmt"
import "core:slice"
import "core:strings"
import ast "core:odin/ast"


// A strong write in the current straight-line region supersedes earlier
// values. At a join, call or possible alias, use the normal points-to set.
cleanup_callable_field :: proc(r:^Cleanup_Reader,base:Cleanup_Value,name:string,fallback:int) -> int {
    idx:=r.b.index
    events:=r.b.field_events[r.entry]
    cursor:=r.cursor
    for _ in 0..<128 {
        if cursor<=0 { break }
        event:=events[cursor-1]; cursor=event.previous
        switch event.kind {
        case .Birth: if event.id==base.id { return fallback }
        case .Access:
            field:=idx.fields[event.id]
            if !field.write || field.name!=name || field.record!=base.members { continue }
            if field.base!=base.id {
                if field.base in idx.objects && base.id in idx.objects { continue }
                return fallback
            }
            input:=cleanup_edges(idx.backward,field.node)
            if field.replace && len(input.arcs)==1 {
                edge:=cleanup_at(input,0)
                if edge.kind==.Flow && edge.call==0 { return edge.to }
            }
            return fallback
        case .Call,.Async_Call,.Join,.Exit: return fallback
        }
    }
    return fallback
}

// Seed a static provider table at the same per-object slots that the
// points-to solver uses for field reads. No initializer code is executed.
cleanup_global_callables :: proc(r:^Cleanup_Reader,base:int,record:string,lit:^ast.Comp_Lit) -> bool {
    b:=r.b; idx:=b.index
    members:=b.record_fields[record]
    found:=false
    for element,i in lit.elems {
        x:=element; name:=""
        if field,ok:=element.derived.(^ast.Field_Value); ok { x=field.value; name=name_of(field.field) }
        else if i<len(members) { name=members[i].name }
        key:=cat(record,".",name)
        value:=0
        if b.signatures[key]!=nil {
            value=cleanup_proc_value(r,ast.unparen_expr(x)).id
        } else if nested,ok:=ast.unparen_expr(x).derived.(^ast.Comp_Lit); ok {
            child:=b.field_types[key]
            if !b.owns[child] { continue }
            child_object:=cleanup_id(idx)
            if cleanup_global_callables(r,child_object,child,nested) {
                idx.objects[child_object]=child
                value=child_object
            }
        }
        if value!=0 {
            storage:=cleanup_named(idx,fmt.aprintf("@%d.%s",base,name))
            cleanup_link(idx,value,storage)
            found=true
        }
    }
    return found
}

Memory_Call_Reason :: enum { Resolved, External_Effects, External_Input, Missing_Callback_Contract, Provider_Field, Inactive_Source, Caller_Value, Runtime_Value, Search_Limit }
memory_call_reason :: proc(reason:Memory_Call_Reason) -> string {
    switch reason {
    case .Resolved: return ""
    case .External_Effects: return "Memory effects of the external declaration are unknown"
    case .External_Input: return "Callback input came from external code without a source binding"
    case .Missing_Callback_Contract: return "Callback invocation and userdata binding are unknown"
    case .Provider_Field: return "No procedure reached this field on the selected target"
    case .Inactive_Source: return "Receiver initializer is inactive on the selected target"
    case .Caller_Value: return "Caller-supplied procedure has no identified target"
    case .Runtime_Value: return "Runtime procedure value has no complete source binding"
    case .Search_Limit: return "Target search reached its limit"
    }
    return ""
}
Cleanup_Callback_Argument :: struct { site:Cleanup_Site, value,registrar:int }
cleanup_callback_arguments :: proc(r:^Cleanup_Reader,n:^ast.Call_Expr,args:[]Cleanup_Value,registrar,known:int) {
    file:=r.b.catalog.entries[r.entry].file
    for arg,i in args {
        if i==known || arg.id==0 || arg.signature==nil && arg.id not_in r.b.index.proc_objects && arg.id not_in r.b.external_values { continue }
        site:=memory_source_site(r,n,fmt.aprintf("%s (argument %d)",source_slice(file,n.expr),i+1),arg.binding)
        append(&r.b.opaque_arguments,Cleanup_Callback_Argument{site,arg.id,registrar})
    }
}
cleanup_classify_calls :: proc(b:^Cleanup_Builder,pts:map[int][dynamic]int) {
    idx:=b.index
    formals:=make(map[int]bool,b.scratch)
    for _,info in b.procs { for param in info.params { formals[param]=true } }
    opaque:=make(map[int]bool,b.scratch)
    for &r in idx.indirect {
        if idx.points_limited { r.reason=.Search_Limit }
        else if r.reason==.Resolved && len(r.external_targets)>0 { r.reason=.External_Effects }
        else if r.reason==.Resolved && len(idx.call_targets[r.call])==0 {
            if r.callee in idx.field_slot { r.reason=.Provider_Field }
            else if formals[r.callee] { r.reason=.Caller_Value }
            else { r.reason=.Runtime_Value }
        }
        slice.sort(r.external_targets[:])
        reason:=memory_call_reason(r.reason)
        if r.reason==.External_Effects && len(r.external_targets)==1 && b.catalog.entries[r.external_targets[0]].kind==.Foreign {
            reason=MEMORY_FOREIGN_STOP
        }
        if reason=="" && r.possible_external { reason="Additional call targets are unresolved" }
        if reason!="" { for read in r.argument_reads { idx.opaque_reasons[read]=reason } }
        opaque[r.call]=r.possible_external || idx.points_limited || len(idx.call_targets[r.call])==0
    }
    // Receiving a function value does not prove an external API called it,
    // or identify which of the registration arguments will reach its body.
    for a in b.opaque_arguments {
        if a.registrar!=0 && !opaque[a.registrar] { continue }
        call:=cleanup_id(idx)
        row:=Cleanup_Indirect{mode=.Callback,call=call,callee=a.value,possible_external=true,reason=.Missing_Callback_Contract}
        facts:=pts[a.value]
        for fact in facts {
            if fact%CLEANUP_LAYERS!=1 { continue }
            object:=cleanup_fact_value(fact)
            if entry,ok:=idx.proc_objects[object]; ok { memory_append_unique(&row.supplied_targets,entry) }
            if entry,ok:=b.external_values[object]; ok { memory_append_unique(&row.supplied_targets,entry) }
        }
        slice.sort(row.supplied_targets[:])
        idx.call_sites[call]=a.site
        append(&idx.indirect,row)
    }
}

// The same dispatcher can receive different functions at different calls.
// Bind "this formal selects this implementation" like a boolean formal. A
// forwarding wrapper passes its own decision on to the inner invocation.
cleanup_callable_guards :: proc(b:^Cleanup_Builder,pts:map[int][dynamic]int) {
    idx:=b.index
    formals:=make(map[int]int,b.scratch)
    for entry,info in b.procs { for p in info.params { formals[p]=entry } }
    variables:=make(map[[2]int]int,b.scratch)
    queue:=make([dynamic][2]int,b.scratch)
    decision :: proc(idx:^Cleanup_Index,vars:^map[[2]int]int,queue:^[dynamic][2]int,formal,target:int)->Cleanup_Predicate {
        key:=[2]int{formal,target}; id:=vars^[key]
        if id==0 { id=cleanup_id(idx); vars^[key]=id; append(queue,key) }
        return cleanup_decision(&idx.conditions,id,GUARD_FALSE,GUARD_TRUE)
    }
    for r in idx.indirect {
        targets:=idx.call_targets[r.call]
        if r.mode!=.Call || len(targets)<2 && !r.possible_external { continue }
        if r.callee not_in formals || formals[r.callee]!=idx.call_sites[r.call].entry { continue }
        for target in targets {
            test:=decision(idx,&variables,&queue,r.callee,target)
            idx.target_selection[{r.call,target}]=test
            info:=b.procs[target]
            for v in info.params { idx.callable_guards[{r.call,v}]=test }
            for v in info.results { idx.callable_guards[{r.call,v}]=test }
            idx.callable_guards[{r.call,info.ambient}]=test
            idx.callable_guards[{r.call,info.temp}]=test
        }
    }
    for head:=0;head<len(queue);head+=1 {
        pair:=queue[head]; param,target:=pair[0],pair[1]
        incoming:=cleanup_edges(idx.backward,param)
        for arc in incoming.arcs {
            edge:=cleanup_bound(incoming,arc)
            if edge.kind!=.Flow || edge.call>=0 { continue }
            call:= -edge.call; actual:=edge.to
            truth:=GUARD_UNKNOWN
            if caller,formal:=formals[actual]; formal && caller==idx.call_sites[call].entry {
                truth=decision(idx,&variables,&queue,actual,target)
            } else {
                choices:bit_set[enum{Yes,No,Unknown}]
                facts:=pts[actual]
                for fact in facts {
                    if fact%CLEANUP_LAYERS!=1 { continue }
                    object:=cleanup_fact_value(fact)
                    if value,ok:=idx.proc_objects[object]; ok { if value==target { choices+={.Yes} } else { choices+={.No} } }
                    else if object in b.external_values { choices+={.No} } else { choices+={.Unknown} }
                }
                if choices=={.Yes} { truth=GUARD_TRUE }
                if choices=={.No} { truth=GUARD_FALSE }
            }
            key:=[2]int{call,variables[pair]}
            if old,ok:=b.boolean_args[key]; ok && old!=truth { truth=GUARD_UNKNOWN }
            b.boolean_args[key]=truth
        }
    }
}

// Interpret the result in the scope that declared the callable type. Its
// type can itself be another procedure or a record containing callbacks.
cleanup_callable_result :: proc(r:^Cleanup_Reader,sig:^ast.Proc_Type,position,id:int,decl:^Catalog_Entry=nil) -> Cleanup_Value {
    v:=Cleanup_Value{id=id}
    if sig==nil || sig.results==nil { return v }
    scope:=decl
    if scope==nil { scope=r.b.signature_scopes[sig] }
    if scope==nil { return v }
    index:=0
    for field in sig.results.list {
        index+=max(1,len(field.names))
        if index<=position { continue }
        typ:=source_slice(scope.file,field.type)
        cleanup_container_type(r,&v,typ,scope)
        v.signature=cleanup_signature(r.b,scope,field.type)
        v.allocator=cleanup_expr_type_identity(r.b,scope,field.type)==CLEANUP_ALLOCATOR_TYPE
        v.pointer=strings.has_prefix(typ,"^")
        v.thread_handle=cleanup_thread_handle_type(r.b,scope,typ)
        if key:=cleanup_type_key(r.b,scope,typ); r.b.types[key] { v.members=key }
        break
    }
    return v
}

// An opaque mutator can replace a callable in a passed record. A may-write
// keeps both the visible implementation and the open runtime alternative.
cleanup_open_callable_fields :: proc(r:^Cleanup_Reader,arg:Cleanup_Value,call:int) {
    if !arg.pointer || arg.id==0 { return }
    members,ok:=r.b.callable_fields[arg.members]
    if !ok { return }
    for member in members {
        field:=cleanup_field_node(r,arg.id,arg.members,member,true)
        cleanup_open_callable(r.b,call,field)
    }
}

cleanup_open_callable :: proc(b:^Cleanup_Builder,call,destination:int) {
    unknown:=cleanup_id(b.index); b.index.objects[unknown]="#runtime_proc"
    if call==0 { cleanup_link(b.index,unknown,destination) }
    else { append(&b.open_callable_writes,[3]int{call,unknown,destination}) }
}

// Evaluate procedure-valued defaults in the declaring file's import scope.
// For local declarations this runs only after the enclosing path is active.
cleanup_default_callables :: proc(b:^Cleanup_Builder,decl:^Catalog_Entry,entry:int,params:[]int) {
    if decl.value==nil { return }
    lit,ok:=decl.value.derived.(^ast.Proc_Lit)
    if !ok || lit.type.params==nil { return }
    reader:=Cleanup_Reader{b=b,entry=entry}
    pos:=0
    for field in lit.type.params.list {
        count:=max(1,len(field.names))
        if field.default_value!=nil {
            value:=cleanup_proc_value(&reader,ast.unparen_expr(field.default_value))
            if value.id!=0 { for j in pos..<min(pos+count,len(params)) { b.default_procs[params[j]]=value.id } }
        }
        pos+=count
    }
}
