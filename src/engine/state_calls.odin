package engine

import "base:runtime"
import ast "core:odin/ast"
import "core:time"

State_Argument :: struct { expr:^ast.Call_Expr, key:State_Parameter_Key, outputs:[]^State_Alias }
State_Parameter_Call :: struct { expr:^ast.Call_Expr, callee:int }

// A local procedure constant shadows package declarations and builtins
// throughout its block. The catalog identifies its literal by source offset.
state_local_procedure :: proc(n:^ast.Value_Decl) -> ^ast.Proc_Lit {
    if n.is_mutable || len(n.names)!=1 || len(n.values)!=1 { return nil }
    x:=ast.unparen_expr(n.values[0])
    if x==nil { return nil }
    lit,_:=x.derived.(^ast.Proc_Lit)
    return lit
}

// Nested bodies are scanned independently. Preserve just the immutable
// names available to a literal, including siblings declared after it.
State_Procedure_Scope :: struct {
    parent:^State_Procedure_Scope,
    names:map[string]^Catalog_Entry,
}

state_predeclare :: proc(r:^State_Reader,statements:[]^ast.Stmt,parent:^State_Procedure_Scope,uncertain:=false) {
    for stmt in statements {
        if stmt==nil { continue }
        #partial switch n in stmt.derived {
        case ^ast.When_Stmt:
            scope:=Body_Projection{catalog=r.b.c,entry=r.entry,frame= -1}
            choice:=body_when_choice(&scope,n.cond)
            for arm,i in ([2]^ast.Stmt{n.body,n.else_stmt}) {
                if arm==nil || i==0 && choice==.No || i==1 && choice==.Yes { continue }
                children:=[]^ast.Stmt{arm}
                if block,ok:=arm.derived.(^ast.Block_Stmt); ok { children=block.stmts }
                state_predeclare(r,children,parent,uncertain || choice==.Unknown)
            }
        case ^ast.Value_Decl:
            if n.is_mutable { continue }
            if r.procedures==parent {
                r.procedures=new(State_Procedure_Scope)
                r.procedures.parent=parent
            }
            d:^Catalog_Entry
            if lit:=state_local_procedure(n); lit!=nil {
                r.b.literal_scopes[lit]=r.procedures
                state_deferred_declaration(r.b,n)
                if !uncertain && lit.type!=nil && !lit.type.generic {
                    d=r.b.c.navigation.active[catalog_literal_key(r.entry.file,lit)]
                }
            }
            // A generic, alias or unknown when arm must still block the
            // outer declaration. Leave its calls unresolved.
            for name in n.names { r.procedures.names[name_of(name)]=d }
        }
    }
}

// The implicit call belongs to the caller's scope. The annotated procedure's
// own body may be read-only even if its cleanup writes through the arguments.
State_Deferred_Call :: struct {
    callback:^ast.Expr,
    inputs,outputs,by_pointer:bool,
}

state_deferred_declaration :: proc(b:^State_Builder,n:^ast.Value_Decl) {
    for attr in n.attributes { for elem in attr.elems {
        f,ok:=elem.derived.(^ast.Field_Value)
        if !ok { continue }
        rule:=State_Deferred_Call{callback=f.value}
        switch name_of(f.field) {
        case "deferred_in": rule.inputs=true
        case "deferred_out": rule.outputs=true
        case "deferred_in_out": rule.inputs=true; rule.outputs=true
        case "deferred_in_by_ptr": rule.inputs=true; rule.by_pointer=true
        case "deferred_out_by_ptr": rule.outputs=true; rule.by_pointer=true
        case "deferred_in_out_by_ptr": rule.inputs=true; rule.outputs=true; rule.by_pointer=true
        case: continue
        }
        for x in n.values { b.deferred_calls[ast.unparen_expr(x)]=rule }
    } }
}

// Inputs precede results in deferred_in_out. Resolve the callback where
// the attribute is declared. Unsupported targets retain the Call gap.
state_deferred_argument :: proc(r:^State_Reader,call:^ast.Call_Expr,helper:^Catalog_Entry,rule:State_Deferred_Call,slot:int) -> u32 {
    if rule.by_pointer { return 0 }
    scope:=State_Reader{b=r.b,entry=helper,procedures=r.b.literal_scopes[helper.value]}
    target:=state_unshadowed(&scope,rule.callback)
    if target==nil || target.kind!=.Procedure || target.body==nil || slot>=len(target.params) { return 0 }
    append(&r.b.arguments,State_Argument{expr=call,key={target,slot}})
    return u32(len(r.b.arguments))
}

state_deferred_results :: proc(r:^State_Reader,call:^ast.Call_Expr,helper:^Catalog_Entry,outputs:[]^State_Alias) {
    rule:=r.b.deferred_calls[helper.value]
    if !rule.outputs { return }
    first:=len(helper.params) if rule.inputs else 0
    for output,i in outputs {
        if output==nil { continue }
        id:=state_deferred_argument(r,call,helper,rule,first+i)
        state_alias_link(r,output,nil,{token=call,kind=.Read,reason=.Call,call=id,via_alias=true,deferred=true,conditional=r.conditional})
    }
}

// Match only a terminal operand to a formal. In f(g(p)), p belongs to g.
// Compound expressions retain the walk's conservative escape handling.
state_call_argument :: proc(r:^State_Reader,call:^ast.Call_Expr,target:^Catalog_Entry,arg:^ast.Expr,i:int) -> bool {
    label:=""
    if field,named:=arg.derived.(^ast.Field_Value); named { label=name_of(field.field) }
    position:=cleanup_argument_position(target.params[:],nil,i,label)
    if position<0 { return false }
    old:=r.reason; r.reason=.Call; defer r.reason=old
    state_operand(r,{expr=call,key={target,position}},memory_argument(arg))
    return true
}

// An argument and an explicit return both transfer just their terminal
// value. Only a return has a nonzero result slot.
state_operand :: proc(r:^State_Reader,argument:State_Argument,expr:^ast.Expr,result:u16=0) {
    if expr==nil { return }
    source:=ast.unparen_expr(expr)
    if source==nil { state_parameter_incomplete(r,expr); return }
    #partial switch n in source.derived {
    case ^ast.Ternary_If_Expr:
        state_walk(r,n.cond)
        old:=r.conditional; r.conditional=true
        state_operand(r,argument,n.x,result); state_operand(r,argument,n.y,result)
        r.conditional=old
        return
    case ^ast.Ternary_When_Expr:
        scope:=Body_Projection{catalog=r.b.c,entry=r.entry,frame= -1}
        choice:=body_when_choice(&scope,n.cond)
        old:=r.conditional; r.conditional=old || choice==.Unknown
        if choice!=.No { state_operand(r,argument,n.x,result) }
        if choice!=.Yes { state_operand(r,argument,n.y,result) }
        r.conditional=old
        return
    }
    kind:=State_Access_Kind.Read
    if unary,ok:=source.derived.(^ast.Unary_Expr); ok && unary.op.text=="&" {
        kind=.Address
        source=ast.unparen_expr(unary.expr)
        if source==nil { state_parameter_incomplete(r,expr); return }
    }
    #partial switch _ in source.derived {
    case ^ast.Ident,^ast.Selector_Expr,^ast.Deref_Expr,^ast.Index_Expr,^ast.Slice_Expr,^ast.Call_Expr:
    case: state_walk(r,expr); return
    }

    v:=state_value(r,source,true,address=kind==.Address)
    if kind==.Address { v.alias=state_alias_watch(r,v,source) }
    state_record_site(r,v,kind)
    if v.token==nil { v.token=source } // a subslice's receiver was already emitted
    if result!=0 {
        if kind==.Address || v.typ.pointers>0 || v.typ.is_slice {
            state_parameter_use(r,v,kind,result=result)
        } else { state_parameter_use(r,v,kind) }
        return
    }
    id:u32
    if (v.root==.Parameter || v.alias!=nil) && (kind==.Address || v.typ.pointers>0 || v.typ.is_slice) {
        append(&r.b.arguments,argument)
        id=u32(len(r.b.arguments))
    }
    state_parameter_use(r,v,kind,call=id)
    if rule:=r.b.deferred_calls[argument.key.entry.value]; rule.inputs && (id!=0 || rule.by_pointer) {
        // Most attributes capture the evaluated value. A by-pointer
        // cleanup can also observe rebindings of the actual argument.
        if rule.by_pointer { v.alias=state_alias_watch(r,v,source,delayed=true) }
        old:=r.deferred; r.deferred=true; defer r.deferred=old
        cleanup:=state_deferred_argument(r,argument.expr,argument.key.entry,rule,argument.key.position)
        state_parameter_use(r,v,kind,.Call,call=cleanup)
    }
}

// A caller may pass the address of a local value copy. Writes to that
// copy's own slots stop there, but writes through a reference inside it
// must still reach the original input. Keep both facts independently.
State_Call_Fact :: enum u8 { Slot, Shared, Unknown }
State_Call_Proof :: struct {
    use:u32, // one-based in the local parameter's uses, zero if absent
    distance:u32,
    next:State_Call_Fact,
}
State_Call_Work :: struct { parameter:int, fact:State_Call_Fact }
State_Call_Edge :: struct { caller,use,next:int }
State_Call_Solver :: struct {
    index:^State_Index,
    profile:^State_Parameter_Profile,
    queue:[dynamic]State_Call_Work,
}

state_call_project :: proc(u:^State_Parameter_Use,fact:State_Call_Fact) -> (State_Call_Fact,bool) {
    if fact==.Unknown { return .Unknown,true }
    if u.projection==.Local && fact==.Slot { return .Slot,false }
    if fact==.Shared { return .Shared,true }
    // A plain pointer argument still needs a dereference in the callee.
    // An address already names its destination. Slicing selects backing
    // storage once, at the first slice step. For a fixed array it stays
    // inline, even when the view is later indexed or passed to a callee.
    crossings:=0
    view:=false
    for step in u.path {
        if !view && step.through { crossings+=1 }
        view=step.kind==.Slice
    }
    if !view && u.call!=0 && u.projection==.Value { crossings+=1 }
    return .Shared if crossings>1 else .Slot,true
}

// Breadth first propagation chooses a shortest witness. Resolve ties by
// source position within the caller, independently of declaration order.
state_call_prefer :: proc(p:^State_Parameter,a,b:State_Call_Proof) -> bool {
    if b.use==0 || a.distance!=b.distance { return b.use==0 || a.distance<b.distance }
    x,y:=p.uses[a.use-1].token,p.uses[b.use-1].token
    if x!=nil && y!=nil && x.pos.offset!=y.pos.offset { return x.pos.offset<y.pos.offset }
    // A builtin can write the header and backing elements at one token.
    // Prefer the header regardless of alias edge insertion order.
    if x==y && len(p.uses[a.use-1].path)!=len(p.uses[b.use-1].path) {
        return len(p.uses[a.use-1].path)<len(p.uses[b.use-1].path)
    }
    if a.use!=b.use { return a.use<b.use }
    return a.next<b.next
}

state_call_add :: proc(s:^State_Call_Solver,id:int,fact:State_Call_Fact,proof:State_Call_Proof) {
    p:=&s.index.parameters[id]
    if fact!=.Unknown {
        if proof.distance==0 {
            if p.direct==0 || state_call_prefer(p,proof,{use=p.direct}) { p.direct=proof.use }
        } else if state_call_prefer(p,proof,p.indirect) { p.indirect=proof }
    }
    dst:=&p.proof[fact]
    if dst.use==0 {
        append(&s.queue,State_Call_Work{id,fact})
        if s.profile!=nil { s.profile.facts+=1 }
    }
    if state_call_prefer(p,proof,dst^) { dst^=proof }
}

// Link only after every body has been visited. A missing formal (including
// an excluded body) retains its Call gap. Reverse adjacency and the work
// queue die with the build arena, leaving only use-to-callee links and proofs.
state_propagate_calls :: proc(b:^State_Builder,index:^State_Index,scratch:runtime.Allocator) {
    n:=len(index.parameters)
    if n==0 { return }
    profile:=b.options.parameter_profile
    start:time.Tick
    if profile!=nil { start=time.tick_now() }
    defer if profile!=nil { profile.propagate+=time.tick_since(start) }
    out:=profile.storage if profile!=nil && profile.storage.procedure!=nil else context.allocator
    context.allocator=scratch
    count:=0
    for &p in index.parameters {
        if state_stopping(b) { return }
        for &u in p.uses {
            if u.call==0 { continue }
            arg:=b.arguments[u.call-1]
            if arg.key in index.by_parameter { count+=1 } else { u.call=0 }
        }
    }
    index.calls=make([]State_Parameter_Call,count,out)
    heads:=make([]int,n)
    edges:=make([]State_Call_Edge,count)
    s:=State_Call_Solver{index=index,profile=profile}
    reserve(&s.queue,n*len(State_Call_Fact))
    pos:=0
    for &p,i in index.parameters {
        if state_stopping(b) { return }
        for &u,j in p.uses {
            if u.call!=0 {
                arg:=b.arguments[u.call-1]
                target:=index.by_parameter[arg.key]
                index.calls[pos]={arg.expr,target}
                edges[pos]={i,j,heads[target]}
                pos+=1
                heads[target]=pos
                u.call=u32(pos)
                u.reason=.None
            } else if u.reason!=.None {
                if u.reason==.Call && profile!=nil { profile.unresolved+=1 }
                state_call_add(&s,i,.Unknown,{use=u32(j+1)})
            } else if u.kind==.Write || u.kind==.Read_Write {
                fact,_:=state_call_project(&u,.Slot)
                state_call_add(&s,i,fact,{use=u32(j+1)})
            }
        }
    }
    if profile!=nil { profile.resolved+=pos }
    for cursor:=0; cursor<len(s.queue); cursor+=1 {
        if state_stopping(b) { return }
        item:=s.queue[cursor]
        proof:=index.parameters[item.parameter].proof[item.fact]
        if profile!=nil { profile.visits+=1 }
        for id:=heads[item.parameter]; id!=0; {
            if state_stopping(b) { return }
            edge:=edges[id-1]
            id=edge.next
            u:=&index.parameters[edge.caller].uses[edge.use]
            fact,ok:=state_call_project(u,item.fact)
            if ok { state_call_add(&s,edge.caller,fact,{u32(edge.use+1),proof.distance+1,item.fact}) }
        }
    }
    for &p in index.parameters {
        if p.direct!=0 { p.effect=.Direct }
        else if p.indirect.use!=0 { p.effect=.Indirect }
        else if p.proof[.Unknown].use!=0 { p.effect=.Unknown }
        else { p.effect=.Read_Only }
    }
}
State_Parameter_Hop :: struct {
    parameter:^State_Parameter,
    use:^State_Parameter_Use, // actual operand or final store/gap
    call:^ast.Call_Expr, // nil at the terminal use
}
State_Parameter_Explanation :: struct {
    status:State_Query_Status,
    hops:[dynamic]State_Parameter_Hop,
    path:[dynamic]State_Parameter_Step,
    more,path_limited:bool,
    next_key:State_Parameter_Key,
    next_parameter:^State_Parameter,
    next_proof:State_Call_Proof,
    address:bool,
}

// Request each kind independently, even on a parameter with a direct store.
// The result arrays use the caller's allocator. Their pointers, like the
// parameter query itself, borrow the attached catalog and State generation.
// A nonzero limit bounds the initial page. Unpaged walks are iterative.
state_parameter_explain :: proc(index:^State_Index,key:State_Parameter_Key,effect:State_Parameter_Effect,
                                limit:=0) -> State_Parameter_Explanation {
    p,status:=state_parameter_query(index,key)
    if status!=.Ready { return {status=status} }
    proof:State_Call_Proof
    switch effect {
    case .Direct: proof.use=p.direct
    case .Indirect: proof=p.indirect
    case .Unknown: proof=p.proof[.Unknown]
    case .Read_Only: return {status=.Ready} if p.effect==.Read_Only else {status=.Invalid}
    }
    if proof.use==0 { return {status=.Invalid} }
    result:=State_Parameter_Explanation{status=.Ready,next_proof=proof}
    state_parameter_append(index,&result,p,limit)
    return result
}

// Resume at the next callee, preserving the path and the exact fact selected
// by the caller. Replaying a prefix or selecting the callee's headline would
// respectively make deep navigation quadratic or lose the copy projection.
state_parameter_more :: proc(index:^State_Index,result:^State_Parameter_Explanation,limit:int) -> State_Query_Status {
    if !result.more || limit<=0 { return .Invalid }
    p,status:=state_parameter_query(index,result.next_key)
    if status!=.Ready { return status }
    if p!=result.next_parameter { return .Invalid }
    state_parameter_append(index,result,p,limit)
    return .Ready
}

state_parameter_append :: proc(index:^State_Index,result:^State_Parameter_Explanation,start:^State_Parameter,limit:int) {
    p:=start
    proof:=result.next_proof
    n:=int(proof.distance)+1
    count:=min(limit,n) if limit>0 else n
    result.more=count<n
    first:=len(result.hops)
    if first+count>cap(result.hops) { reserve(&result.hops,max(first+count,2*cap(result.hops))) }
    resize(&result.hops,first+count)
    for &hop in result.hops[first:] {
        u:=&p.uses[proof.use-1]
        hop.parameter=p
        hop.use=u
        state_parameter_extend(index,result,u)
        if u.call==0 { break }
        call:=index.calls[u.call-1]
        hop.call=call.expr
        p=&index.parameters[call.callee]
        proof=p.proof[proof.next]
    }
    result.next_parameter=p
    result.next_key=p.key
    result.next_proof=proof
}

// A field search and the default explanation must compose identical paths.
state_parameter_extend :: proc(index:^State_Index,result:^State_Parameter_Explanation,u:^State_Parameter_Use) {
    address:=result.address
    // Forwarding an address through a bare parameter preserves it.
    // Its first explicit dereference merely recovers the actual slot.
    for step,i in u.path {
        if result.path_limited { break }
        if i==0 {
            consume:=address && step.kind==.Dereference
            address=false
            if consume { continue }
        }
        if i==0 && step.kind==.Field && len(result.path)>0 && result.path[len(result.path)-1].kind==.Dereference {
            pop(&result.path)
        }
        if len(result.path)>=index.parameter_path_limit {
            result.path_limited=true
            break
        }
        append(&result.path,step)
    }
    if u.call!=0 && u.projection!=.Value { address=true }
    result.address=address
}
