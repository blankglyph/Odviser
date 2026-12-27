package engine

import "core:mem"
import ast "core:odin/ast"
import "core:slice"
import "core:time"

// Each definite local assignment creates a new value. Edges connect those
// values, so only loop back edges require iteration. Never revisit the syntax
// to propagate a fact: the field/global index must see each site just once.
State_Alias :: struct {
    edges:^State_Alias_Edge,
    origins:^State_Alias_Fact,
    count:int,
}
State_Alias_Edge :: struct {
    next:^State_Alias_Edge,
    to:^State_Alias, // nil for a terminal use
    use:State_Parameter_Use,
    reference:bool, // the selected value can itself carry references
}
State_Alias_Origin :: struct {
    parameter:^State_Parameter_Draft,
    path:[]State_Parameter_Step,
    // An address adds one level of indirection. &copy.x refers to a
    // local slot, whereas &p.x points at storage owned by the caller.
    address:enum u8 { None, Local, Shared },
    alias_offset:u32,
    returned:State_Return_Link,
}
State_Alias_Fact :: struct {
    origin:State_Alias_Origin,
    value:^State_Alias,
    next,queued:^State_Alias_Fact,
}
State_Alias_Watch :: struct {
    offset:int,
    value:^State_Alias,
    next:^State_Alias_Watch,
}
State_Alias_Rebind :: struct {
    slot:int,
    offset:int,
    value:^State_Alias,
    at:^ast.Node,
    optional:bool,
    next:^State_Alias_Rebind,
}
State_Alias_Defer :: struct {
    locals:int,
    changed:^State_Alias_Rebind,
}
State_Alias_Flow :: struct {
    first,last:^State_Alias_Fact,
    watches,deferred,outer_deferred:^State_Alias_Watch,
    registering:^State_Alias_Defer,
    pending:^State_Alias_Rebind,
    exited:bool,
    loop:State_Alias_Loop,
    cases:^State_Alias_Cases,
}

state_reference :: proc(t:State_Type) -> bool {
    return t.pointers>0 || !t.scalar
}

state_alias_limit :: proc(r:^State_Reader,p:^State_Parameter_Draft,at:^ast.Node) {
    if p.limited { return }
    p.limited=true
    append(&p.uses,State_Parameter_Use{token=at,kind=.Read,reason=.Limit,via_alias=true})
    if profile:=r.b.options.parameter_profile; profile!=nil { profile.limits+=1 }
}

// A fact is queued at most once per value, even in a cycle. On saturation
// retain the known paths and flag both the existing and incoming origins.
state_alias_add :: proc(r:^State_Reader,value:^State_Alias,origin:State_Alias_Origin,at:^ast.Node) {
    if len(origin.path)>r.b.options.alias_depth {
        state_alias_limit(r,origin.parameter,at)
        return
    }
    for f:=value.origins; f!=nil; f=f.next {
        a:=f.origin
        if a.parameter==origin.parameter && a.address==origin.address && slice.equal(a.path,origin.path) { return }
    }
    if value.count>=r.b.options.alias_limit {
        for f:=value.origins; f!=nil; f=f.next { state_alias_limit(r,f.origin.parameter,at) }
        state_alias_limit(r,origin.parameter,at)
        return
    }
    f:=new(State_Alias_Fact,r.b.aliases)
    f^={origin,value,value.origins,nil}
    value.origins=f
    value.count+=1
    if profile:=r.b.options.parameter_profile; profile!=nil { profile.largest=max(profile.largest,value.count) }
    if r.flow.last==nil { r.flow.first=f } else { r.flow.last.queued=f }
    r.flow.last=f
}

state_alias_link :: proc(r:^State_Reader,from,to:^State_Alias,use:State_Parameter_Use,reference:=true) {
    if from==nil || from==to { return }
    edge:=new(State_Alias_Edge,r.b.aliases)
    edge^={from.edges,to,use,reference}
    from.edges=edge
    if p:=r.b.options.parameter_profile; p!=nil && to!=nil { p.edges+=1 }
}

// An ordinary assignment copies the selected slot. A subsequent access is
// shared only after following a pointer, slice or other reference in it.
state_alias_project :: proc(r:^State_Reader,base:State_Alias_Origin,edge:^State_Alias_Edge) {
    use:=edge.use
    path,tail:=base.path,use.path
    shared:=false
    for step,i in tail {
        if i==0 && base.address==.Local || i>0 && tail[i-1].kind==.Slice { continue }
        shared=shared || step.through
    }
    write:=use.kind==.Write || use.kind==.Read_Write
    if !shared && use.reason==.None && (write || edge.to==nil && use.kind!=.Address && use.result==0) { return }
    if !shared && !edge.reference && !write && use.reason!=.Unresolved { return }
    // Dereferencing an address recovers the original slot. Selecting a
    // field from a copied record uses the same path as implicit dereference.
    addressed:=len(tail)>0 && base.address!=.None
    if addressed && tail[0].kind==.Dereference { tail=tail[1:]; addressed=false }
    implicit:=len(tail)>0 && tail[0].kind==.Field && len(path)>0 && path[len(path)-1].kind==.Dereference
    if implicit { path=path[:len(path)-1] }
    if len(path)+len(tail)>r.b.options.alias_depth {
        state_alias_limit(r,base.parameter,use.token)
        return
    }
    if len(tail)>0 {
        joined:=make([]State_Parameter_Step,len(path)+len(tail),r.b.aliases)
        copy(joined,path); copy(joined[len(path):],tail)
        // Preserve the reference crossing when a copied record's
        // explicit dereference becomes an implicit field selection.
        // An implicit dereference of &slot also recovers that slot. Count
        // the original crossing only once when projecting through a copy.
        if addressed { joined[len(path)].through=false }
        if implicit { joined[len(path)].through=true }
        path=joined
    }
    if edge.to!=nil {
        origin:=State_Alias_Origin{parameter=base.parameter,path=path,alias_offset=base.alias_offset,returned=base.returned}
        // Merge and loop edges have no binding of their own.
        if use.via_alias && use.token!=nil { origin.alias_offset=u32(use.token.pos.offset+1) }
        if use.kind==.Address {
            origin.address=.Shared if shared else .Local
        } else if len(use.path)==0 {
            origin.address=base.address
        } else if !shared && use.path[len(use.path)-1].kind==.Slice {
            origin.address=.Local // a view into a copied fixed array
        }
        state_alias_add(r,edge.to,origin,use.token)
    } else {
        // The flow arena is cleared before the next procedure.
        evidence:=use
        evidence.path=slice.clone(path)
        evidence.alias_offset=base.alias_offset
        evidence.returned=base.returned
        if use.call!=0 || use.result!=0 {
            if use.kind==.Address {
                evidence.projection=.Address if shared else .Local
            } else if len(use.path)==0 {
                if base.address==.Local { evidence.projection=.Local }
                if base.address==.Shared { evidence.projection=.Address }
            } else if !shared && use.path[len(use.path)-1].kind==.Slice {
                evidence.projection=.Local
            }
        }
        if evidence.result!=0 && evidence.projection==.Local {
            // A view into a local copy cannot establish a caller-owned result.
            evidence.result=0; evidence.reason=.Return
        }
        append(&base.parameter.uses,evidence)
    }
}

state_alias_solve :: proc(r:^State_Reader) {
    defer mem.dynamic_arena_reset(&r.b.alias_arena)
    defer state_save_outputs(r)
    if r.flow.first==nil { return }
    profile:=r.b.options.parameter_profile
    start:time.Tick
    if profile!=nil { start=time.tick_now() }
    defer if profile!=nil { profile.solve+=time.tick_since(start) }
    for fact:=r.flow.first; fact!=nil; fact=fact.queued {
        if state_stopping(r.b) { return }
        for edge:=fact.value.edges; edge!=nil; edge=edge.next {
            state_alias_project(r,fact.origin,edge)
        }
    }
}

state_alias_use :: proc(r:^State_Reader,v:State_Value,kind:State_Access_Kind,problem:State_Parameter_Reason,call:u32,result:u16,model:State_Model_Package) {
    reason:=problem
    if kind==.Write || kind==.Read_Write {
        if len(v.steps)==0 { return } // rebinding the local itself
    } else if result==0 && reason==.None && (kind==.Address || state_reference(v.typ)) {
        reason=r.reason
    }
    if result==0 && reason==.None && len(v.steps)==0 && kind!=.Address { return }
    state_alias_link(r,v.alias,nil,{token=v.token,path=v.steps,kind=kind,reason=reason,
        conditional=r.conditional,deferred=r.deferred,via_alias=true,call=call,result=result,origin={model=model}},state_reference(v.typ))
}

state_alias_merge :: proc(r:^State_Reader,a,b:^State_Alias,at:^ast.Node) -> ^State_Alias {
    if a==nil { return b }
    if b==nil || a==b { return a }
    value:=new(State_Alias,r.b.aliases)
    state_alias_link(r,a,value,{token=at})
    state_alias_link(r,b,value,{token=at})
    if p:=r.b.options.parameter_profile; p!=nil { p.merges+=1 }
    return value
}

// A deferred expression or an address of a local observes its storage.
// Include future bindings as well as the value visible at this point.
state_alias_watch :: proc(r:^State_Reader,v:State_Value,at:^ast.Node,delayed:=false) -> ^State_Alias {
    if v.root!=.Local || !state_reference(v.typ) || r.first_parameter==len(r.b.parameters) { return v.alias }
    // &q.field on a pointer pins the selected target. An inline field,
    // like the local slot itself, can be replaced by assigning to q.
    for step in v.steps { if step.through { return v.alias } }
    list:=&r.flow.watches
    end:^State_Alias_Watch
    if delayed {
        // A defer expires at its own block exit. Never share its future
        // assignments with a saved address or a defer in another scope.
        list=&r.flow.deferred
        end=r.flow.outer_deferred
    }
    for w:=list^; w!=end; w=w.next {
        if w.offset!=v.offset { continue }
        if delayed {
            // Link each later assignment once per slot and scope. Earlier
            // defers see future bindings, but the reverse is not true.
            earlier:=w.value
            w.value=new(State_Alias,r.b.aliases)
            state_alias_link(r,w.value,earlier,{token=at})
        }
        // Only the current environment includes all incoming branches.
        return state_alias_merge(r,v.alias,w.value,at)
    }
    watch:=new(State_Alias_Watch,r.b.aliases)
    watch^={v.offset,new(State_Alias,r.b.aliases),list^}
    list^=watch
    return state_alias_merge(r,v.alias,watch.value,at)
}

// Visit each deferred statement once. Its own assignments can affect later
// expressions inside it, but ordinary code continues with the old bindings.
// Only save slots that actually change, including an assignment to nil.
state_alias_defer :: proc(r:^State_Reader,stmt:^ast.Stmt) {
    outer,previous:=r.flow.registering,r.deferred
    registration:=State_Alias_Defer{locals=len(r.locals)}
    r.flow.registering=&registration
    r.deferred=true
    state_scoped(r,stmt,false)
    r.flow.registering,r.deferred=outer,previous
    for b:=registration.changed; b!=nil; {
        v:=&r.locals[b.slot]
        v.alias,b.value=b.value,v.alias
        next:=b.next
        b.next=r.flow.pending
        r.flow.pending=b
        b=next
    }
}

state_alias_assign :: proc(r:^State_Reader,i:int,value:^State_Alias,at:^ast.Node,exiting:=false) {
    v:=&r.locals[i]
    if d:=r.flow.registering; d!=nil && i<d.locals {
        b:=d.changed
        for b!=nil && b.slot!=i { b=b.next }
        if b==nil {
            b=new(State_Alias_Rebind,r.b.aliases)
            b^={slot=i,offset=v.offset,value=v.alias,at=at,next=d.changed}
            d.changed=b
        }
        b.optional=b.optional || r.conditional
    }
    for head in ([2]^State_Alias_Watch{r.flow.watches,r.flow.deferred}) {
        for w:=head; w!=nil; w=w.next {
            if w.offset==v.offset { state_alias_link(r,value,w.value,{token=at}) }
        }
        // Earlier defers already observed this assignment at registration.
        // Later ones execute before it. Only saved addresses still need it.
        if exiting { break }
    }
    v.alias=value
}

// The last registered defer runs first. A conditional assignment can leave
// the binding in place, including changes made after registration.
state_alias_apply_defers :: proc(r:^State_Reader,end:^State_Alias_Rebind) {
    for b:=r.flow.pending; b!=end; b=b.next {
        if b.slot>=len(r.locals) || r.locals[b.slot].offset!=b.offset {
            state_alias_link(r,b.value,nil,{token=b.at,reason=.Unsupported,via_alias=true})
            continue
        }
        value:=b.value
        if b.optional { value=state_alias_merge(r,r.locals[b.slot].alias,value,b.at) }
        state_alias_assign(r,b.slot,value,b.at,exiting=true)
        // A return, break or continue already left this path. Saved
        // addresses can see the new value, but fallthrough cannot.
        if r.flow.exited { r.locals[b.slot].alias=nil }
    }
    r.flow.pending=end
}

// Only a top-level reference expression transfers an origin. Nested uses
// (arguments, casts, literal elements) retain the ordinary escape rules.
state_alias_rhs :: proc(r:^State_Reader,x:^ast.Expr,dst:State_Value,nested:=false) -> ^State_Alias {
    expr:=ast.unparen_expr(x)
    source:=expr
    kind:=State_Access_Kind.Read
    #partial switch n in expr.derived {
    case ^ast.Ident,^ast.Selector_Expr,^ast.Deref_Expr,^ast.Index_Expr,^ast.Slice_Expr,^ast.Call_Expr:
    case ^ast.Unary_Expr:
        if n.op.text!="&" { state_walk(r,x); return nil }
        source=n.expr
        kind=.Address
    case ^ast.Ternary_If_Expr:
        state_walk(r,n.cond)
        return state_alias_choice(r,expr,n.x,n.y,dst)
    case ^ast.Ternary_When_Expr:
        scope:=Body_Projection{catalog=r.b.c,entry=r.entry,frame= -1}
        switch body_when_choice(&scope,n.cond) {
        case .Yes: return state_alias_rhs(r,n.x,dst,true)
        case .No: return state_alias_rhs(r,n.y,dst,true)
        case .Unknown: return state_alias_choice(r,expr,n.x,n.y,dst)
        }
    case:
        if _,literal:=expr.derived.(^ast.Comp_Lit); literal {
            old:=r.reason; r.reason=.Store; defer r.reason=old
            if nested { state_walk(r,x) } else { state_rhs(r,x,dst) }
        } else { state_walk(r,x) }
        return nil
    }
    v:=state_value(r,source,true,address=kind==.Address)
    state_record_site(r,v,kind)
    if kind==.Address { v.alias=state_alias_watch(r,v,source) }
    if v.token==nil { v.token=source } // slice receivers were already read
    if v.alias==nil || kind==.Address || !state_reference(v.typ) {
        old:=r.reason; r.reason=.None
        state_parameter_use(r,v,kind)
        r.reason=old
    }
    return state_alias_transfer(r,v,kind,source)
}

state_alias_transfer :: proc(r:^State_Reader,v:State_Value,kind:State_Access_Kind,source:^ast.Expr) -> ^State_Alias {
    if kind==.Read && !state_reference(v.typ) { return nil }
    if v.alias!=nil {
        to:=new(State_Alias,r.b.aliases)
        state_alias_link(r,v.alias,to,{token=v.token,path=v.steps,kind=kind,conditional=r.conditional,
            deferred=r.deferred,via_alias=true},state_reference(v.typ))
        return to
    }
    if v.root==.Parameter {
        for p in r.b.parameters[r.first_parameter:] {
            if p.binding.offset!=v.offset { continue }
            to:=new(State_Alias,r.b.aliases)
            origin:=State_Alias_Origin{parameter=p,path=v.steps,alias_offset=u32(source.pos.offset+1)}
            if kind==.Address { origin.address=.Shared }
            state_alias_add(r,to,origin,v.token)
            if profile:=r.b.options.parameter_profile; profile!=nil { profile.edges+=1 }
            return to
        }
    }
    return nil
}

state_alias_choice :: proc(r:^State_Reader,expr,left,right:^ast.Expr,dst:State_Value) -> ^State_Alias {
    old:=r.conditional; r.conditional=true; defer r.conditional=old
    a:=state_alias_rhs(r,left,dst,true)
    b:=state_alias_rhs(r,right,dst,true)
    return state_alias_merge(r,a,b,expr)
}

state_alias_slot :: proc(r:^State_Reader,x:^ast.Expr) -> int {
    id,ok:=ast.unparen_expr(x).derived.(^ast.Ident)
    if !ok || id.name=="_" { return -1 }
    v,local:=state_local(r,id.name)
    // An &item range binding denotes the selected element, even when
    // the entire pointer or record is replaced through its bare name.
    if !local || v.root!=.Local || v.target.owner!=nil || len(v.steps)!=0 || !state_reference(v.typ) { return -1 }
    for i:=len(r.locals)-1; i>=0; i-=1 {
        if r.locals[i].offset==v.offset && r.locals[i].path==id.name { return i }
    }
    return -1
}

// Save just the value pointers, keeping the walk's lexical scope and type
// resolution intact. A nil entry denotes a value with no tracked origin.
state_alias_save :: proc(r:^State_Reader) -> []^State_Alias {
    if r.first_parameter==len(r.b.parameters) { return nil }
    saved:=make([]^State_Alias,len(r.locals),r.b.aliases)
    for v,i in r.locals { saved[i]=v.alias }
    return saved
}

state_alias_fork :: proc(r:^State_Reader,body,other:^ast.Stmt,when_arms:=false) {
    before:=state_alias_save(r)
    mark,old,exited:=len(r.locals),r.conditional,r.flow.exited
    r.conditional=true
    left:[]State_Value
    if when_arms {
        state_when_arm(r,body)
        if len(before)>0 { left=slice.clone(r.locals[mark:],r.b.aliases) }
    } else { state_walk(r,body) }
    resize(&r.locals,mark)
    left_exited:=r.flow.exited
    r.flow.exited=exited
    for &v,i in before { v,r.locals[i].alias=r.locals[i].alias,v }
    if when_arms { state_when_arm(r,other) } else { state_walk(r,other) }
    r.flow.exited=left_exited && r.flow.exited
    for v,i in before { r.locals[i].alias=state_alias_merge(r,v,r.locals[i].alias,body) }
    if when_arms && len(before)>0 && (len(left)>0 || len(r.locals)>mark) {
        state_when_bindings(r,mark,left,body)
    } else { resize(&r.locals,mark) }
    r.conditional=old
}

// A when arm declares names in its enclosing block. Keep both possible
// origins for a compatible binding. Where the arms disagree, don't invent a
// common type or let an unresolved name silently verify an escaped input.
state_when_bindings :: proc(r:^State_Reader,mark:int,left:[]State_Value,at:^ast.Node) {
    names:=make(map[string]int,len(left),r.b.aliases)
    for v,i in left { names[v.path]=i }
    count:=mark
    for v in r.locals[mark:] {
        if i,ok:=names[v.path]; ok && state_same_storage_type(v.typ,left[i].typ) && v.using_fields==left[i].using_fields {
            joined:=v
            joined.alias=state_alias_merge(r,left[i].alias,v.alias,at)
            for head in ([2]^State_Alias_Watch{r.flow.watches,r.flow.deferred}) {
                for w:=head; w!=nil; w=w.next {
                    if w.offset==left[i].offset { w.offset=v.offset }
                }
            }
            left[i].alias=nil
            r.locals[count]=joined
            count+=1
        } else {
            state_alias_link(r,v.alias,nil,{token=v.token,reason=.Unsupported,via_alias=true})
        }
    }
    for v in left { state_alias_link(r,v.alias,nil,{token=v.token,reason=.Unsupported,via_alias=true}) }
    resize(&r.locals,count)
}

// All iterations share a header value for each local. The entry and back
// edges include the zero-iteration case, and even a first-iteration nil can
// acquire an origin from an assignment at the end of the loop.
State_Alias_Loop :: struct {
    header,breaks,continues:[]^State_Alias,
    outer_cases:^State_Alias_Cases,
    outer_pending:^State_Alias_Rebind,
}

state_alias_loop_begin :: proc(r:^State_Reader,at:^ast.Node) -> State_Alias_Loop {
    outer:=r.flow.loop
    header:=state_alias_save(r)
    for &value,i in header {
        v:=&r.locals[i]
        if v.root!=.Local || !state_reference(v.typ) { continue }
        value=new(State_Alias,r.b.aliases)
        state_alias_link(r,v.alias,value,{token=at})
        v.alias=value
    }
    r.flow.loop={header=header,outer_cases=r.flow.cases,outer_pending=r.flow.pending}
    r.flow.cases=nil
    return outer
}

// Branch exits bypass subsequent assignments. A continue still evaluates
// the loop post statement, while a break goes straight to the exit.
state_alias_exit :: proc(r:^State_Reader) {
    if r.first_parameter==len(r.b.parameters) { return }
    r.flow.exited=true
    for &v in r.locals { v.alias=nil }
}

state_alias_branch :: proc(r:^State_Reader,n:^ast.Node,token:string,labeled:bool) {
    if r.first_parameter==len(r.b.parameters) { return }
    if labeled || token=="fallthrough" {
        for v in r.locals {
            if v.alias!=nil { state_alias_link(r,v.alias,nil,{token=n,reason=.Unsupported,via_alias=true}) }
        }
        for b:=r.flow.pending; b!=nil; b=b.next {
            state_alias_link(r,b.value,nil,{token=n,reason=.Unsupported,via_alias=true})
        }
        return
    }
    loop:=&r.flow.loop
    exits:=&loop.breaks
    outer:=loop.outer_pending
    if token=="continue" || token=="or_continue" { exits=&loop.continues }
    else if r.flow.cases!=nil { exits=&r.flow.cases.after; outer=r.flow.cases.outer_pending }
    if exits^==nil { exits^=make([]^State_Alias,len(loop.header),r.b.aliases) }
    // Only defers inside the scopes being left run on the branch. Keep
    // the success path of an or_break/or_continue untouched.
    leaving:[]^State_Alias
    if r.flow.pending!=outer {
        leaving=state_alias_save(r)
        for b:=r.flow.pending; b!=outer; b=b.next {
            if b.slot>=len(exits^) || r.locals[b.slot].offset!=b.offset { continue }
            leaving[b.slot]=state_alias_merge(r,leaving[b.slot],b.value,b.at) if b.optional else b.value
        }
    }
    for &v,i in exits^ {
        v=state_alias_merge(r,v,leaving[i] if leaving!=nil else r.locals[i].alias,n)
    }
    if token=="break" || token=="continue" { state_alias_exit(r) }
}

state_alias_loop_end :: proc(r:^State_Reader,at:^ast.Node,outer:State_Alias_Loop,post:^ast.Stmt=nil) {
    loop:=r.flow.loop
    for v,i in loop.continues { r.locals[i].alias=state_alias_merge(r,v,r.locals[i].alias,at) }
    state_scoped(r,post)
    for value,i in loop.header {
        if value!=nil && value!=r.locals[i].alias && r.locals[i].alias!=nil {
            state_alias_link(r,r.locals[i].alias,value,{token=at})
            if p:=r.b.options.parameter_profile; p!=nil { p.merges+=1 }
        }
        r.locals[i].alias=value
    }
    for v,i in loop.breaks { r.locals[i].alias=state_alias_merge(r,v,r.locals[i].alias,at) }
    r.flow.cases=loop.outer_cases
    r.flow.loop=outer
}

State_Alias_Cases :: struct {
    before,after:[]^State_Alias,
    outer_pending:^State_Alias_Rebind,
    has_default:bool,
}

state_alias_cases :: proc(r:^State_Reader) -> State_Alias_Cases {
    saved:=state_alias_save(r)
    return {before=saved,after=make([]^State_Alias,len(saved),r.b.aliases),outer_pending=r.flow.pending}
}

state_alias_case :: proc(r:^State_Reader,c:^State_Alias_Cases,arm:^ast.Case_Clause) {
    r.flow.exited=false
    if len(arm.list)==0 { c.has_default=true }
    for v,i in c.before {
        c.after[i]=state_alias_merge(r,c.after[i],r.locals[i].alias,arm)
        r.locals[i].alias=v
    }
}

state_alias_cases_end :: proc(r:^State_Reader,c:State_Alias_Cases,at:^ast.Node) {
    for v,i in c.after {
        r.locals[i].alias=v if c.has_default else state_alias_merge(r,v,c.before[i],at)
    }
}

// Capture the iterable before installing the loop header. Reassigning a
// slice inside the body doesn't change the backing store being traversed.
// Unsupported iterators keep their Range gaps, including both arms of a
// compound expression whose storage can't be identified here.
state_range_element :: proc(r:^State_Reader,n:^ast.Range_Stmt,t:State_Type) -> ^State_Alias {
    source:=ast.unparen_expr(n.expr)
    supported:=false
    if source!=nil && len(n.vals)>0 && t.element!=nil && t.map_key==nil && t.pointers<=1 && r.first_parameter<len(r.b.parameters) {
        #partial switch _ in source.derived {
        case ^ast.Ident,^ast.Selector_Expr,^ast.Deref_Expr,^ast.Index_Expr,^ast.Slice_Expr,^ast.Call_Expr:
            supported=true
        }
    }
    if !supported { state_parameter_walk(r,n.expr,.Range); return nil }

    old:=r.reason; r.reason=.Range; defer r.reason=old
    v:=state_value(r,source,true,address=t.fixed)
    state_record_site(r,v,.Read)
    if v.token==nil { v.token=source }
    r.reason=.None
    state_parameter_use(r,v,.Read)
    if v.root!=.Parameter && v.alias==nil && !t.fixed { return nil }
    name:=n.vals[0]
    kind:=State_Access_Kind.Read
    if ref,ok:=name.derived.(^ast.Unary_Expr); ok {
        name=ref.expr
        kind=.Address
    }
    if name==nil || name_of(name)=="_" { return nil }
    // A fixed array lives in its owner. An address of a local array can
    // observe an assignment to that owner during the loop.
    if t.fixed { v.alias=state_alias_watch(r,v,source) }
    state_parameter_step(r,&v,{kind=.Element})
    v.token=name
    v.typ=t.element^
    return state_alias_transfer(r,v,kind,name)
}
