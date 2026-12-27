package engine

import ast "core:odin/ast"
import "core:slice"

// One representative transfer. Both indices are one-based in the immutable
// use lists, so a link survives sorting sites and publishing the drafts.
State_Return_Link :: struct { argument,source:u32 }

state_return_source :: proc(index:^State_Index,p:^State_Parameter,u:^State_Parameter_Use) -> (^State_Parameter,^State_Parameter_Use) {
    link:=u.returned
    if link.argument==0 { return nil,nil }
    arg:=p.uses[link.argument-1]
    callee:=&index.parameters[index.calls[arg.call-1].callee]
    return callee,&callee.uses[link.source-1]
}

// Return edges are specific to an invocation. A result from identity(a)
// must never pick up identity(b)'s consumers, even in the same procedure.
state_call_outputs :: proc(r:^State_Reader,call:^ast.Call_Expr,target:^Catalog_Entry,first_type:State_Type,first:int) -> []^State_Alias {
    outputs:[]^State_Alias
    for &arg in r.b.arguments[first:] {
        if arg.expr!=call || arg.key.entry!=target { continue } // nested or implicit cleanup call
        if outputs==nil {
            for _,i in target.results {
                t:=first_type if i==0 else state_result_type(r.b,target,i)
                if t.pointers==0 && !t.is_slice { continue }
                if outputs==nil { outputs=make([]^State_Alias,len(target.results)) }
                outputs[i]=new(State_Alias,r.b.aliases)
            }
            if outputs==nil { return nil }
            append(&r.outputs,outputs)
        }
        arg.outputs=outputs
    }
    return outputs
}

// A body normally releases its entire alias graph immediately. Keep only
// continuations reachable from a result. Copy prior origins too, so local and
// returned alternatives share the same deduplication and saturation bounds.
// The forwarding map handles back edges without recursing on the input.
state_save_outputs :: proc(r:^State_Reader) {
    if len(r.outputs)==0 || state_stopping(r.b) { return }
    saved:map[^State_Alias]^State_Alias
    queue:[dynamic]^State_Alias
    save :: proc(node:^State_Alias,saved:^map[^State_Alias]^State_Alias,queue:^[dynamic]^State_Alias) -> ^State_Alias {
        if node==nil { return nil }
        if copy,ok:=saved^[node]; ok { return copy }
        copy:=new(State_Alias)
        saved^[node]=copy
        append(queue,node)
        return copy
    }
    for outputs in r.outputs {
        for &node in outputs { node=save(node,&saved,&queue) }
    }
    for i:=0;i<len(queue);i+=1 {
        if state_stopping(r.b) { return }
        node:=queue[i]
        dst:=saved[node]
        dst.count=node.count
        for f:=node.origins; f!=nil; f=f.next {
            fact:=new(State_Alias_Fact)
            fact^={f.origin,dst,dst.origins,nil}
            fact.origin.path=slice.clone(f.origin.path)
            dst.origins=fact
        }
        link:=&dst.edges
        for edge:=node.edges; edge!=nil; edge=edge.next {
            item:=new(State_Alias_Edge)
            item^=edge^
            item.use.path=slice.clone(edge.use.path)
            item.to=save(edge.to,&saved,&queue)
            link^=item
            link=&item.next
        }
    }
}

State_Return_Event :: struct {
    parameter:^State_Parameter_Draft,
    use:State_Parameter_Use,
    position:u32,
    next:^State_Return_Event,
}
State_Return_Join :: struct { arguments,results:^State_Return_Event }

state_return_connect :: proc(r:^State_Reader,actual,returned:^State_Return_Event) {
    u:=actual.use
    arg:=r.b.arguments[u.call-1]
    slot:=int(returned.use.result)-1
    if slot>=len(arg.outputs) || arg.outputs[slot]==nil {
        state_alias_limit(r,actual.parameter,arg.expr)
        return
    }
    origin:=State_Alias_Origin{parameter=actual.parameter,path=u.path,returned={actual.position,returned.position}}
    if u.projection==.Address { origin.address=.Shared }
    if u.projection==.Local { origin.address=.Local }
    // Compose the actual, the callee's returned path, then the caller's
    // continuation. The source of the transfer lives in the caller's file.
    use:=State_Parameter_Use{token=arg.expr,via_alias=true,path=returned.use.path}
    if returned.use.projection==.Address { use.kind=.Address }
    state_alias_project(r,origin,&State_Alias_Edge{to=arg.outputs[slot],use=use,reference=true})
    if p:=r.b.options.parameter_profile; p!=nil { p.projections+=1 }
}

// Both sides can arrive late. A result may be forwarded as another actual
// argument, returned again, or both. Each new pair only queues local facts.
state_return_event :: proc(r:^State_Reader,joins:^map[State_Parameter_Key]State_Return_Join,p:^State_Parameter_Draft,i:int) {
    u:=p.uses[i]
    key:=p.key
    if u.call!=0 {
        arg:=r.b.arguments[u.call-1]
        if arg.outputs==nil { return }
        key=arg.key
    } else if u.result==0 { return }
    _,join,_,_:=map_entry(joins,key)
    if u.result!=0 {
        count:=0
        for item:=join.results; item!=nil; item=item.next {
            if item.use.result!=u.result { continue }
            if item.use.projection==u.projection && slice.equal(item.use.path,u.path) { return }
            count+=1
        }
        if count>=r.b.options.alias_limit { state_alias_limit(r,p,u.token); return }
    }
    item:=new(State_Return_Event)
    item.parameter=p; item.use=u; item.position=u32(i+1)
    if u.result!=0 {
        item.next=join.results; join.results=item
        for arg:=join.arguments; arg!=nil; arg=arg.next {
            if state_stopping(r.b) { return }
            state_return_connect(r,arg,item)
        }
    } else {
        item.next=join.arguments; join.arguments=item
        for result:=join.results; result!=nil; result=result.next {
            state_return_connect(r,item,result)
        }
    }
}

// Resolve result flows before publishing uses and propagating ordinary call
// effects. A write or escape inside a returning helper still propagates.
state_solve_returns :: proc(b:^State_Builder) {
    joins:map[State_Parameter_Key]State_Return_Join
    r:=State_Reader{b=b}
    // A result with several paths can feed the same write token. Seed
    // participating inputs in stable order so declaration order cannot
    // change the representative witness or which origins reach the cap.
    seeds:[dynamic]^State_Parameter_Draft
    for p in b.parameters {
        if state_stopping(b) { return }
        for &u in p.uses {
            if u.result!=0 || u.call!=0 && b.arguments[u.call-1].outputs!=nil {
                append(&seeds,p)
                break
            }
        }
    }
    slice.sort_by(seeds[:],proc(a,b:^State_Parameter_Draft)->bool {
        if a.key.entry.name!=b.key.entry.name { return a.key.entry.name<b.key.entry.name }
        if a.binding.file!=b.binding.file { return a.binding.file<b.binding.file }
        return a.binding.offset<b.binding.offset
    })
    for p in seeds {
        if state_stopping(b) { return }
        for i in 0..<len(p.uses) {
            u:=p.uses[i]
            if u.result!=0 || u.call!=0 { state_return_event(&r,&joins,p,i) }
        }
    }
    for fact:=r.flow.first; fact!=nil; fact=fact.queued {
        if state_stopping(b) { return }
        p:=fact.origin.parameter
        for edge:=fact.value.edges; edge!=nil; edge=edge.next {
            n:=len(p.uses)
            state_alias_project(&r,fact.origin,edge)
            if n<len(p.uses) { state_return_event(&r,&joins,p,n) }
        }
    }
}

// Destructuring evaluates the call once. All result origins are bound after
// reading the arguments, including when a destination reuses an argument.
state_tuple :: proc(r:^State_Reader,values:[]^ast.Expr,count:int) -> ([]^State_Alias,bool) {
    if count<2 || len(values)!=1 || r.first_parameter==len(r.b.parameters) { return nil,false }
    x:=ast.unparen_expr(values[0])
    if x==nil { return nil,false }
    if _,ok:=x.derived.(^ast.Call_Expr); !ok { return nil,false }
    outputs:[]^State_Alias
    state_value(r,x,true,tuple=&outputs)
    if len(outputs)!=0 && len(outputs)!=count {
        for output in outputs { state_alias_link(r,output,nil,{token=x,reason=.Unsupported,via_alias=true}) }
        return nil,true
    }
    return outputs,true
}
