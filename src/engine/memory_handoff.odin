package engine

import "core:fmt"
import "core:mem"
import ast "core:odin/ast"
import "core:slice"
import "core:strings"

// A route groups observations at a declared channel endpoint. Two controller
// objects can use the same field declaration without sharing a runtime queue.
Handoff_Stage :: enum { Prepare, Sent, Failed, Received, Discard, Shutdown }
Handoff_Kind :: enum { Send, Receive, Worker, Store, Release, Return, Move, Copy, Borrow, Scratch_End, Close, Destroy, Join, Unresolved }
Handoff_Transition :: struct {
    stage:Handoff_Stage, kind:Handoff_Kind,
    detail:string, site,support:Cleanup_Site,
}
Handoff_Route :: struct { channel,element:string, transitions:[dynamic]Handoff_Transition, related:[dynamic]int }
Handoff_Operation :: struct {
    kind:Handoff_Kind, call:^ast.Call_Expr `memory_cache:"transient"`, site:Cleanup_Site,
    key,label,element:string, payload:^ast.Expr `memory_cache:"transient"`,
}

handoff_record_channel :: proc(r:^Cleanup_Reader,n:^ast.Call_Expr,api:string,args:[]Cleanup_Value) {
    kind:Handoff_Kind
    switch api {
    case "core:sync/chan.send","core:sync/chan.try_send": kind=.Send
    case "core:sync/chan.recv","core:sync/chan.try_recv": kind=.Receive
    case "core:sync/chan.close": kind=.Close
    case "core:sync/chan.destroy": kind=.Destroy
    case: return
    }
    b:=r.b; at:=location(n)
    if at in b.channel_sites { return }
    arg:=cleanup_argument_index(n.args,"c",0); if arg<0 { return }
    x:=ast.unparen_expr(memory_argument(n.args[arg]))
    if u,ok:=x.derived.(^ast.Unary_Expr); ok && u.op.text=="&" { x=ast.unparen_expr(u.expr) }
    entry:=&b.catalog.entries[r.entry]
    site:=memory_source_site(r,n,source_slice(entry.file,n.expr),0)
    op:=Handoff_Operation{kind=kind,call=n,site=site,label=source_slice(entry.file,x)}
    // Observe the operands already evaluated by the memory reader. Evaluating
    // a selector a second time would create additional field-access evidence.
    value:=args[arg]
    slot:=0
    op.element=value.channel_element
    if field,ok:=x.derived.(^ast.Selector_Expr); ok {
        if decl:=value.type_scope; decl!=nil && decl.kind==.Type && value.channel_element!="" {
            op.key=cat(decl.key,".",field.field.name)
            op.label=cat(decl.name,".",field.field.name)
        } else if pkg:=b.packages[entry.file][name_of(field.expr)]; pkg!="" {
            slot=b.globals[cat(pkg,"::",field.field.name)]
        }
    } else if name:=name_of(x); name!="" {
        slot=r.names[name]; if slot==0 { slot=b.globals[cleanup_symbol(r,name)] }
    }
    if op.key=="" {
        if slot!=0 {
            op.key=fmt.aprintf("slot %d",cleanup_inventory_slot(b.index,slot))
            op.label=cat(entry.name," · ",op.label) if !b.index.shared[slot] else cat(entry.package_name,".",op.label)
        } else {
            op.key=fmt.aprintf("unresolved %d %d",r.entry,at.offset)
            op.label=cat(op.label," (unresolved channel)")
        }
    }
    if kind==.Send {
        pos:=cleanup_argument_index(n.args,"data",1); if pos<0 { return }
        op.payload=memory_argument(n.args[pos])
    }
    if b.channel_sites==nil { b.channel_sites=make(map[Source_Location]Handoff_Operation,b.work) }
    b.channel_sites[at]=op
}

Handoff_Write :: struct { node:^ast.Node, lhs,rhs:^ast.Expr, result:int }
Handoff_Body :: struct {
    entry:int, file:^ast.File,
    unordered_writes:bool,
    writes:[dynamic]Handoff_Write, calls:[dynamic]^ast.Call_Expr, returns:[dynamic]^ast.Return_Stmt,
    branches:[dynamic]^ast.If_Stmt, blocks:[dynamic]^ast.Block_Stmt, defers:[dynamic]^ast.Defer_Stmt, loops:[dynamic]^ast.Node,
}
Handoff_Search :: struct {
    b:^Cleanup_Builder, route:^Handoff_Route, retain:mem.Allocator,
    bodies:map[int]^Handoff_Body, incoming:map[int][dynamic]Cleanup_Site,
    targets:map[Source_Location]int, release_arg:map[Source_Location]int, fresh:map[Source_Location]Cleanup_Allocation,
}

handoff_visit :: proc(v:^ast.Visitor,node:^ast.Node)->^ast.Visitor {
    if node==nil { return nil }
    body:=(^Handoff_Body)(v.data)
    lhs,rhs:[]^ast.Expr
    #partial switch n in node.derived {
    case ^ast.Proc_Lit: return nil
    case ^ast.Block_Stmt: append(&body.blocks,n)
    case ^ast.If_Stmt: append(&body.branches,n)
    case ^ast.Call_Expr: append(&body.calls,n)
    case ^ast.Return_Stmt: append(&body.returns,n)
    case ^ast.Defer_Stmt: append(&body.defers,n)
    case ^ast.For_Stmt,^ast.Range_Stmt: append(&body.loops,node)
    case ^ast.Value_Decl: lhs=n.names; rhs=n.values
    case ^ast.Assign_Stmt: lhs=n.lhs; if n.op.text=="=" { rhs=n.rhs }
    }
    for x,i in lhs {
        value:^ast.Expr; result:=0
        if len(rhs)==1 { value=rhs[0]; result=i }
        else if i<len(rhs) { value=rhs[i] }
        if n:=len(body.writes); n>0 && body.writes[n-1].node.pos.offset>node.pos.offset { body.unordered_writes=true }
        append(&body.writes,Handoff_Write{node,x,value,result})
    }
    return v
}
handoff_body :: proc(s:^Handoff_Search,entry:int)->^Handoff_Body {
    if existing:=s.bodies[entry]; existing!=nil { return existing }
    decl:=&s.b.catalog.entries[entry]
    body:=new(Handoff_Body); body.entry=entry; body.file=decl.file
    if decl.body!=nil { v:=ast.Visitor{data=body,visit=handoff_visit}; ast.walk(&v,decl.body) }
    s.bodies[entry]=body; return body
}
handoff_site :: proc(body:^Handoff_Body,n:^ast.Node)->Cleanup_Site {
    return {entry=body.entry,source=location(n),text=source_slice(body.file,n)}
}
handoff_add :: proc(s:^Handoff_Search,stage:Handoff_Stage,kind:Handoff_Kind,detail:string,site:Cleanup_Site,support:=Cleanup_Site{}) {
    for x in s.route.transitions {
        if x.stage==stage && x.kind==kind && x.site.source==site.source && x.support.source==support.source && x.detail==detail { return }
    }
    context.allocator=s.retain
    append(&s.route.transitions,Handoff_Transition{stage,kind,strings.clone(detail),site,support})
}
handoff_inside :: proc(inner,outer:^ast.Node)->bool {
    if inner==nil || outer==nil { return false }
    return inner.pos.offset>=outer.pos.offset && inner.end.offset<=outer.end.offset
}
// A definition in a sibling arm or a completed inner scope cannot supply
// this use. Conditional overwrites between the two invalidate a simple alias.
handoff_visible :: proc(body:^Handoff_Body,earlier,later:^ast.Node)->bool {
    if earlier.end.offset>later.pos.offset { return false }
    for block in body.blocks {
        if handoff_inside(earlier,block) && !handoff_inside(later,block) { return false }
    }
    return true
}
handoff_path :: proc(x:^ast.Expr)->string {
    if x==nil { return "" }
    #partial switch n in ast.unparen_expr(x).derived {
    case ^ast.Ident: return n.name
    case ^ast.Selector_Expr:
        if base:=handoff_path(n.expr); base!="" { return cat(base,".",n.field.name) }
    case ^ast.Deref_Expr: return handoff_path(n.expr)
    case ^ast.Unary_Expr: if n.op.text=="&" { return handoff_path(n.expr) }
    }
    return ""
}
handoff_member :: proc(value,root:string)->bool {
    return root!="" && (value==root || strings.has_prefix(value,cat(root,".")))
}
handoff_zero :: proc(x:^ast.Expr)->bool {
    if x==nil { return false }
    if lit,ok:=ast.unparen_expr(x).derived.(^ast.Comp_Lit); ok { return len(lit.elems)==0 }
    return name_of(x)=="nil"
}
handoff_call :: proc(x:^ast.Expr)->^ast.Call_Expr {
    if x==nil { return nil }
    c,_:=ast.unparen_expr(x).derived.(^ast.Call_Expr); return c
}
handoff_call_at :: proc(body:^Handoff_Body,src:Source_Location)->^ast.Call_Expr {
    for c in body.calls { if c.pos.offset==src.offset && c.end.offset==src.end_offset { return c } }
    return nil
}
handoff_formal :: proc(s:^Handoff_Search,target:int,call:^ast.Call_Expr,arg:int)->int {
    if arg<0 || arg>=len(call.args) { return -1 }
    params:=s.b.catalog.entries[target].params
    if named,ok:=call.args[arg].derived.(^ast.Field_Value); ok {
        for p,i in params { if p.name==name_of(named.field) { return i } }
        return -1
    }
    return arg if arg<len(params) else -1
}

// Walk simple reaching assignments backwards until the tracked payload is
// reached. Reassignment, shadowing and unsupported expressions break the link.
handoff_matches :: proc(body:^Handoff_Body,x:^ast.Expr,root:string,origin,at:^ast.Node)->bool {
    value:=handoff_path(x); use:=at
    if root=="" || value=="" { return false }
    // Every alias advances to an earlier definition. In source order
    // discard the suffix permanently. An AST visited out of order (e.g.
    // a loop post statement) still uses the original visibility search.
    end:=len(body.writes)
    for _ in 0..=len(body.writes) {
        found:=false
        for i:=end-1;i>=0;i-=1 {
            w:=body.writes[i]
            if w.node.end.offset>use.pos.offset || origin!=nil && w.node.pos.offset<origin.end.offset { continue }
            key:=handoff_path(w.lhs)
            if !handoff_member(value,key) { continue }
            if !handoff_visible(body,w.node,use) {
                // A shadowed declaration is local to its block.
                if _,decl:=w.node.derived.(^ast.Value_Decl); decl { continue }
                return false
            }
            alias:=handoff_path(w.rhs)
            if origin!=nil && handoff_inside(origin,w.node) && key==root { return true }
            if alias=="" || w.result!=0 { return false }
            if !body.unordered_writes { end=i }
            value=cat(alias,value[len(key):]); use=w.node; found=true; break
        }
        if !found { return handoff_member(value,root) }
    }
    return false
}

// Follow only the selected argument into resolved project procedures, down
// to an indexed free/delete of that parameter or one of its members.
handoff_cleanup :: proc(s:^Handoff_Search,body:^Handoff_Body,c:^ast.Call_Expr,root:string,origin:^ast.Node,depth:=0)->(proof:Cleanup_Site,operand:string,ok:bool) {
    if pos,primitive:=s.release_arg[location(c)]; primitive && pos>=0 && pos<len(c.args) &&
       handoff_matches(body,memory_argument(c.args[pos]),root,origin,c) { return handoff_site(body,c),handoff_path(memory_argument(c.args[pos])),true }
    target,known:=s.targets[location(c)]
    if !known || target<0 { return }
    if depth>=4 { s.b.index.handoff_limited=true; return }
    for arg,i in c.args {
        if !handoff_matches(body,memory_argument(arg),root,origin,c) { continue }
        pos:=handoff_formal(s,target,c,i); if pos<0 { continue }
        child:=handoff_body(s,target); formal:=s.b.catalog.entries[target].params[pos].name
        for inner in child.calls {
            if site,_,ok:=handoff_cleanup(s,child,inner,formal,nil,depth+1); ok { return site,handoff_path(memory_argument(arg)),true }
        }
    }
    return
}

// For a call on the right of a short-circuit condition, reaching it already
// selects the left operand. Before the send executes, the same cleanup arm
// can also be entered by a shutdown check.
handoff_failure_arm :: proc(x:^ast.Expr,call:^ast.Call_Expr,status:string)->(truth,found:bool) {
    if x==nil { return }
    n:=ast.unparen_expr(x)
    if n==cast(^ast.Expr)call || status!="" && name_of(n)==status { return false,true }
    #partial switch expr in n.derived {
    case ^ast.Unary_Expr:
        if expr.op.text=="!" { val,ok:=handoff_failure_arm(expr.expr,call,status); return !val,ok }
    case ^ast.Binary_Expr:
        if (expr.op.text=="||" || expr.op.text=="&&") && handoff_inside(call,expr.right) {
            return handoff_failure_arm(expr.right,call,status)
        }
    }
    return
}
handoff_result :: proc(body:^Handoff_Body,c:^ast.Call_Expr,pos:int)->string {
    for w in body.writes { if w.result==pos && handoff_call(w.rhs)==c { return handoff_path(w.lhs) } }
    return ""
}
// Exclude the arm that only executes when the receive produced no value.
handoff_after_receive :: proc(body:^Handoff_Body,origin:^ast.Call_Expr,at:^ast.Node,status:string)->bool {
    if !handoff_visible(body,origin,at) { return false }
    if status=="" || status=="_" { return true }
    for guard in body.branches {
        if guard.cond.pos.offset<origin.end.offset { continue }
        arm,ok:=handoff_failure_arm(guard.cond,origin,status); if !ok { continue }
        rebound:=false
        for w in body.writes {
            if w.node.pos.offset>=origin.end.offset && w.node.pos.offset<guard.cond.pos.offset && handoff_path(w.lhs)==status { rebound=true }
        }
        if rebound { continue }
        failure:=guard.body if arm else guard.else_stmt
        if handoff_inside(at,failure) { return false }
        success:=guard.else_stmt if arm else guard.body
        if ownership_exits(success) && handoff_visible(body,guard,at) { return false }
    }
    return true
}
handoff_failure :: proc(s:^Handoff_Search,body:^Handoff_Body,op:Handoff_Operation) {
    payload:=handoff_path(op.payload); status:=handoff_result(body,op.call,0); found:=false
    direct_cleanup:=false
    on_failure:=make(map[^ast.Call_Expr]bool)
    for guard in body.branches {
        if !handoff_inside(op.call,guard.cond) {
            if status=="" || !handoff_visible(body,op.call,guard.cond) { continue }
            // Do not use a status overwritten between the send and the test.
            overwritten:=false
            for w in body.writes {
                if w.node.pos.offset>op.call.end.offset && w.node.pos.offset<guard.cond.pos.offset && handoff_path(w.lhs)==status { overwritten=true }
            }
            if overwritten { continue }
        }
        arm,ok:=handoff_failure_arm(guard.cond,op.call,status); if !ok { continue }
        failure:=guard.body if arm else guard.else_stmt
        exits:=ownership_exits(guard.body) && !arm && guard.else_stmt==nil
        for c in body.calls {
            if !handoff_inside(c,failure) && !(exits && handoff_visible(body,guard,c)) { continue }
            on_failure[c]=true
            if proof,operand,yes:=handoff_cleanup(s,body,c,payload,op.call); yes {
                handoff_add(s,.Failed,.Release,fmt.tprintf("The sender runs cleanup for %s on the failed-send path.%s",operand,handoff_condition(body,c)),handoff_site(body,c),proof)
                found=true
                nested:=false
                for branch in body.branches {
                    if branch!=guard && handoff_inside(c,branch) && !handoff_inside(guard,branch) { nested=true }
                }
                if !nested { direct_cleanup=true }
            }
        }
    }
    if !found { handoff_add(s,.Failed,.Unresolved,"The send can fail. Cleanup of this payload by the sender was not traced.",op.site) }
    else if !direct_cleanup { handoff_add(s,.Failed,.Unresolved,"Cleanup was traced under a further condition. Coverage of the other failed-send paths is unresolved.",op.site) }
    for c in body.calls {
        if on_failure[c] { continue }
        after:=handoff_visible(body,op.call,c)
        before_defer:=false
        if !after {
            for d in body.defers {
                if handoff_inside(c,d) && handoff_visible(body,d,op.call) { before_defer=true; break }
            }
        }
        if !after && !before_defer { continue }
        if proof,operand,ok:=handoff_cleanup(s,body,c,payload,op.call); ok {
            handoff_add(s,.Sent,.Unresolved,fmt.tprintf("The sender also has cleanup for %s outside the established failure path. Exclusive ownership after send is unresolved.",operand),handoff_site(body,c),proof)
        }
    }
}


handoff_copy_api :: proc(s:^Handoff_Search,body:^Handoff_Body,c:^ast.Call_Expr,caller:^Handoff_Body=nil,invocation:^ast.Call_Expr=nil)->(copy,scratch:bool) {
    allocation,ok:=s.fresh[location(c)]; if !ok { return }
    entry:=&s.b.catalog.entries[body.entry]
    no_locals:map[string]int
    api:=cleanup_callee(s.b,entry,c.expr,no_locals).api
    copy=api=="core:strings.clone" || api=="core:slice.clone" || api=="new_clone" || api=="core:strings.clone_from_bytes" || api=="core:strings.clone_to_cstring"
    proc_info:=s.b.procs[body.entry]
    scratch=allocation.arena==proc_info.temp || allocation.arena==s.b.index.temp_allocator
    if caller!=nil && invocation!=nil && !scratch {
        for formal,i in proc_info.params {
            if allocation.arena!=formal { continue }
            pos:=cleanup_argument_index(invocation.args,entry.params[i].name,i)
            if pos>=0 { scratch=source_slice(caller.file,ast.unparen_expr(memory_argument(invocation.args[pos])))=="context.temp_allocator" }
            else if i<len(proc_info.defaults) { scratch=proc_info.defaults[i]=="context.temp_allocator" }
        }
    }
    return
}
handoff_live_write :: proc(body:^Handoff_Body,w:Handoff_Write,at:^ast.Node)->bool {
    if !handoff_visible(body,w.node,at) { return false }
    for later in body.writes {
        if later.node.pos.offset<=w.node.pos.offset || later.node.end.offset>at.pos.offset { continue }
        if handoff_member(handoff_path(w.lhs),handoff_path(later.lhs)) && handoff_visible(body,later.node,at) { return false }
    }
    return true
}
handoff_clear_after :: proc(body:^Handoff_Body,w:Handoff_Write,before:^ast.Node)->^ast.Node {
    from:=handoff_path(w.rhs); if from=="" { return nil }
    for block in body.blocks {
        for stmt,i in block.stmts {
            if stmt!=w.node || i+1>=len(block.stmts) { continue }
            next:=block.stmts[i+1]
            if before!=nil && next.end.offset>before.pos.offset { return nil }
            if assign,ok:=next.derived.(^ast.Assign_Stmt); ok && len(assign.lhs)==1 && len(assign.rhs)==1 &&
               handoff_path(assign.lhs[0])==from && handoff_zero(assign.rhs[0]) { return next }
        }
    }
    return nil
}
// A helper's name says nothing about independence. Follow the field actually
// written with a copy operation to the object that this helper returns.
handoff_copy_proof :: proc(s:^Handoff_Search,body:^Handoff_Body,c:^ast.Call_Expr)->(site:Cleanup_Site,scratch,ok:bool) {
    copied,temp:=handoff_copy_api(s,body,c)
    if copied || temp { return handoff_site(body,c),temp,true }
    target,known:=s.targets[location(c)]; if !known || target<0 { return }
    child:=handoff_body(s,target)
    for ret in child.returns {
        if len(ret.results)==0 { continue }
        if inner:=handoff_call(ret.results[0]); inner!=nil {
            copied,temp=handoff_copy_api(s,child,inner,body,c)
            if copied || temp { return handoff_site(child,inner),temp,true }
        }
        result:=handoff_path(ret.results[0]); if result=="" { continue }
        for w in child.writes {
            if w.result!=0 || !handoff_member(handoff_path(w.lhs),result) || !handoff_live_write(child,w,ret) { continue }
            if inner:=handoff_call(w.rhs); inner!=nil {
                copied,temp=handoff_copy_api(s,child,inner,body,c)
                if copied || temp { return handoff_site(child,inner),temp,true }
            }
        }
    }
    return
}
handoff_scratch_input :: proc(s:^Handoff_Search,body:^Handoff_Body,x:^ast.Expr,at:^ast.Node,depth:=0)->(site:Cleanup_Site,ok:bool) {
    if x==nil { return }
    if depth>=6 { s.b.index.handoff_limited=true; return }
    if c:=handoff_call(x); c!=nil {
        _,temp:=handoff_copy_api(s,body,c)
        if temp { return handoff_site(body,c),true }
        return
    }
    if view,ok:=ast.unparen_expr(x).derived.(^ast.Slice_Expr); ok { return handoff_scratch_input(s,body,view.expr,at,depth+1) }
    name:=handoff_path(x); if name=="" { return }
    for w in body.writes {
        if w.result==0 && handoff_path(w.lhs)==name && handoff_live_write(body,w,at) {
            return handoff_scratch_input(s,body,w.rhs,w.node,depth+1)
        }
    }
    return
}
handoff_origin :: proc(s:^Handoff_Search,body:^Handoff_Body,x:^ast.Expr,at:^ast.Node,label:string,depth:int)->bool {
    if x==nil { return false }
    if depth>5 { s.b.index.handoff_limited=true; return false }
    if c:=handoff_call(x); c!=nil {
        if proof,temp,ok:=handoff_copy_proof(s,body,c); ok {
            if temp { handoff_add(s,.Prepare,.Borrow,fmt.tprintf("%s borrows temporary storage. Its lifetime ends when the originating scratch allocator resets.",label),handoff_site(body,c),proof) }
            else {
                handoff_add(s,.Prepare,.Copy,fmt.tprintf("%s carries independently allocated copy data. The supporting statement identifies the copied storage.",label),handoff_site(body,c),proof)
                copied,_:=handoff_copy_api(s,body,c)
                if copied && len(c.args)>0 {
                    for arg in c.args {
                        if named,ok:=arg.derived.(^ast.Field_Value); ok && name_of(named.field)=="allocator" { continue }
                        if input,ok:=handoff_scratch_input(s,body,memory_argument(arg),c); ok {
                            handoff_add(s,.Prepare,.Borrow,fmt.tprintf("Temporary storage supplies the input to the independent copy for %s. The sender queues the copy.",label),input,handoff_site(body,c))
                        }
                    }
                }
            }
            return true
        }
        return false
    }
    if lit,ok:=ast.unparen_expr(x).derived.(^ast.Comp_Lit); ok {
        found:=false
        for elem in lit.elems { if field,ok:=elem.derived.(^ast.Field_Value); ok {
            if handoff_origin(s,body,field.value,at,cat(label,".",name_of(field.field)),depth+1) { found=true }
        } }
        return found
    }
    if view,ok:=ast.unparen_expr(x).derived.(^ast.Slice_Expr); ok { return handoff_origin(s,body,view.expr,at,label,depth+1) }
    root:=handoff_path(x); if root=="" { return false }
    found:=false
    for w in body.writes {
        dst:=handoff_path(w.lhs)
        if w.result!=0 || !handoff_member(dst,root) || !handoff_live_write(body,w,at) { continue }
        subject:=cat(label,dst[len(root):])
        if cleared:=handoff_clear_after(body,w,at); cleared!=nil && handoff_path(w.rhs)!=dst {
            handoff_add(s,.Prepare,.Move,fmt.tprintf("%s takes the existing payload from %s. The previous holder is cleared.",dst,handoff_path(w.rhs)),handoff_site(body,w.node),handoff_site(body,cleared)); found=true
        } else if handoff_origin(s,body,w.rhs,w.node,subject,depth+1) { found=true }
    }
    // A by-value envelope may be prepared by a producer and passed to a send wrapper.
    {
        entry:=&s.b.catalog.entries[body.entry]
        for p,j in entry.params {
            if root!=p.name { continue }
            if depth>=2 && len(s.incoming[body.entry])>0 { s.b.index.handoff_limited=true; continue }
            peers:=s.incoming[body.entry]
            for site in peers {
                caller:=handoff_body(s,site.entry); call:=handoff_call_at(caller,site.source)
                if call==nil { continue }
                pos:=cleanup_argument_index(call.args,p.name,j)
                if pos<0 { continue }
                if handoff_origin(s,caller,memory_argument(call.args[pos]),call,label,depth+1) { found=true }
                else { handoff_add(s,.Prepare,.Unresolved,"The caller supplies this send wrapper's payload. Its backing storage was not traced at this invocation.",site,handoff_site(body,at)) }
            }
        }
    }
    return found
}

handoff_condition :: proc(body:^Handoff_Body,at:^ast.Node)->string {
    inner:^ast.If_Stmt
    for branch in body.branches {
        if handoff_inside(at,branch.body) || handoff_inside(at,branch.else_stmt) {
            if inner==nil || handoff_inside(branch,inner) { inner=branch }
        }
    }
    if inner==nil { return "" }
    arm:="true" if handoff_inside(at,inner.body) else "false"
    return fmt.tprintf(" When %s is %s.",source_slice(body.file,inner.cond),arm)
}
handoff_store_destination :: proc(s:^Handoff_Search,body:^Handoff_Body,move:Handoff_Write,clear:^ast.Node) {
    value:=handoff_path(move.lhs)
    for call in body.calls {
        target,known:=s.targets[location(call)]
        if !known || target<0 || !handoff_visible(body,clear,call) { continue }
        for arg,i in call.args {
            if !handoff_matches(body,memory_argument(arg),value,move.node,call) { continue }
            pos:=handoff_formal(s,target,call,i); if pos<0 { continue }
            child:=handoff_body(s,target); entry:=&s.b.catalog.entries[target]
            for write in child.writes {
                dst:=handoff_path(write.lhs)
                if !handoff_matches(child,write.rhs,entry.params[pos].name,nil,write.node) { continue }
                for p in entry.params {
                    prefix:=cat(p.name,".")
                    if strings.has_prefix(p.type_name,"^") && strings.has_prefix(dst,prefix) &&
                       s.b.index.type_memory.by_key[cat(cleanup_type_key(s.b,entry,p.type_name),".",dst[len(prefix):])]>0 {
                        handoff_add(s,.Received,.Store,fmt.tprintf("%s passes %s to %s, which stores it in %s.",s.b.catalog.entries[body.entry].name,value,entry.name,dst),handoff_site(child,write.node),handoff_site(body,call))
                    }
                }
            }
        }
    }
}
handoff_consume :: proc(s:^Handoff_Search,body:^Handoff_Body,origin:^ast.Call_Expr,root:string,drain:bool,depth:int,closed_worker:=false)->bool {
    if root=="" || root=="_" { return false }
    found:=false
    status:=""
    if depth==0 { status=handoff_result(body,origin,1) }
    for c in body.calls {
        if !handoff_after_receive(body,origin,c,status) { continue }
        if proof,operand,ok:=handoff_cleanup(s,body,c,root,origin); ok {
            stage:=Handoff_Stage.Shutdown if drain else .Discard
            deferred:=false
            for d in body.defers { if handoff_inside(c,d) { deferred=true; break } }
            action:="defers cleanup of" if deferred else "runs cleanup for"
            handoff_add(s,stage,.Release,fmt.tprintf("%s %s %s.%s",s.b.catalog.entries[body.entry].name,action,operand,handoff_condition(body,c)),handoff_site(body,c),proof)
            if closed_worker && deferred {
                handoff_add(s,.Shutdown,.Release,fmt.tprintf("While this worker drains successful receives, its deferred cleanup also runs for %s.",operand),handoff_site(body,c),handoff_site(body,origin))
            }
            found=true
        }
    }
    for w in body.writes {
        if !handoff_after_receive(body,origin,w.node,status) || !handoff_matches(body,w.rhs,root,origin,w.node) { continue }
        if clear:=handoff_clear_after(body,w,nil); clear!=nil && handoff_path(w.lhs)!=handoff_path(w.rhs) {
            handoff_add(s,.Received,.Move,fmt.tprintf("%s takes %s. The consumer clears the old field before further cleanup.",handoff_path(w.lhs),handoff_path(w.rhs)),handoff_site(body,w.node),handoff_site(body,clear))
            handoff_store_destination(s,body,w,clear)
            found=true
        }
    }
    for ret in body.returns {
        if !handoff_after_receive(body,origin,ret,status) { continue }
        for x,i in ret.results {
            if !handoff_matches(body,x,root,origin,ret) { continue }
            handoff_add(s,.Received,.Return,fmt.tprintf("%s returns %s to its caller.",s.b.catalog.entries[body.entry].name,handoff_path(x)),handoff_site(body,ret))
            advanced:=false
            if depth<2 {
                peers:=s.incoming[body.entry]
                for site in peers {
                    caller:=handoff_body(s,site.entry); call:=handoff_call_at(caller,site.source); if call==nil { continue }
                    local:=handoff_result(caller,call,i); if local=="" || local=="_" { continue }
                    handoff_add(s,.Received,.Receive,fmt.tprintf("%s receives the returned %s as %s.",s.b.catalog.entries[caller.entry].name,root,local),site,handoff_site(body,ret))
                    if handoff_consume(s,caller,call,local,false,depth+1) { advanced=true }
                }
            }
            if depth>=2 && len(s.incoming[body.entry])>0 { s.b.index.handoff_limited=true }
            if !advanced { handoff_add(s,.Received,.Unresolved,"The receiver returns the payload. Its subsequent owner or cleanup could not be traced.",handoff_site(body,ret)) }
            found=true
        }
    }
    return found
}

// Link queues only through a resolved spawned procedure and synchronous call
// sites. This relates the worker's roles; member provenance is traced separately.
handoff_worker_roles :: proc(s:^Handoff_Search,op:Handoff_Operation,ops:[]Handoff_Operation,routes:map[string]int,workers:map[int]Cleanup_Site) {
    Step :: struct { entry,depth:int, call:Cleanup_Site }
    pending:=[dynamic]Step{}; append(&pending,Step{op.site.entry,0,op.site})
    seen:=make(map[int]bool)
    limited:=false
    for head:=0;head<len(pending) && head<128;head+=1 {
        here:=pending[head]; if seen[here.entry] { continue }; seen[here.entry]=true
        if launch,ok:=workers[here.entry]; ok {
            worker:=s.b.catalog.entries[here.entry].name
            handoff_add(s,.Prepare,.Worker,fmt.tprintf("Worker %s can reach this send through %s.",worker,here.call.text),here.call,launch)
            for reset in s.b.index.resets {
                if reset.site.entry==here.entry && reset.site.label=="context.temp_allocator" {
                    handoff_add(s,.Prepare,.Scratch_End,"The producing worker resets its temporary storage. Only values that still refer to that storage share this lifetime.",reset.site,here.call)
                }
            }
            for input in ops {
                if input.kind!=.Receive || input.site.entry!=here.entry || input.key==op.key { continue }
                src,dst:=routes[input.key],routes[op.key]
                pair:=[2]int{src,dst}
                for index,i in pair {
                    related:=&s.b.index.handoffs[index].related
                    if !slice.contains(related[:],pair[1-i]) {
                        if related.allocator.procedure==nil { related^=make([dynamic]int,s.retain) }
                        append(related,pair[1-i])
                    }
                }
            }
        }
        callers:=s.incoming[here.entry]
        for call in callers {
            if seen[call.entry] { continue }
            if here.depth>=4 || len(pending)>=128 { limited=true; continue }
            append(&pending,Step{call.entry,here.depth+1,call})
        }
    }
    if limited { s.b.index.handoff_limited=true; handoff_add(s,.Prepare,.Unresolved,"The worker search reached its caller-depth or call-site limit. Additional producing workers may exist.",op.site) }
}

handoff_build :: proc(b:^Cleanup_Builder) {
    if len(b.channel_sites)==0 { return }
    retain:=context.allocator; context.allocator=b.work
    s:=Handoff_Search{b=b,retain=retain,bodies=make(map[int]^Handoff_Body),
        incoming=make(map[int][dynamic]Cleanup_Site),targets=make(map[Source_Location]int),
        release_arg=make(map[Source_Location]int),fresh=make(map[Source_Location]Cleanup_Allocation)}
    idx:=b.index
    workers:=make(map[int]Cleanup_Site)
    async:=make(map[int]bool)
    for record in idx.indirect {
        if record.mode!=.Call && !record.inline_callback { async[record.call]=true }
        targets:=idx.call_targets[record.call]
        if record.mode==.Thread && len(targets)==1 { workers[targets[0]]=idx.call_sites[record.call] }
    }
    // A source may execute in several modeled iterations. Keep the first
    // invocation in construction order, independent of the map seed.
    calls:=make([dynamic]int,0,len(idx.call_sites))
    for id in idx.call_sites { append(&calls,id) }
    slice.sort(calls[:])
    for id in calls {
        site:=idx.call_sites[id]
        if async[id] { continue }
        targets:=idx.call_targets[id]
        if len(targets)!=1 { continue }
        target:=targets[0]
        if prev,seen:=s.targets[site.source]; seen {
            if prev!=target { s.targets[site.source]= -1 }
            continue
        }
        s.targets[site.source]=target
        items:=s.incoming[target]; append(&items,site); s.incoming[target]=items
    }
    for rel in idx.releases { if rel.through==0 { s.release_arg[rel.site.source]=rel.argument } }
    for a in idx.allocations { s.fresh[a.site.source]=a }
    ops:=make([dynamic]Handoff_Operation)
    for _,op in b.channel_sites { append(&ops,op) }
    slice.sort_by(ops[:],proc(a,b:Handoff_Operation)->bool {
        if a.label!=b.label { return a.label<b.label }
        if a.site.source.file!=b.site.source.file { return a.site.source.file<b.site.source.file }
        return a.site.source.offset<b.site.source.offset
    })
    routes:=make(map[string]int)
    for op in ops {
        if op.kind!=.Send && op.kind!=.Receive { continue }
        if op.key in routes { continue }
        routes[op.key]=len(idx.handoffs)
        route:=Handoff_Route{channel=strings.clone(op.label,retain),element=strings.clone(op.element,retain),transitions=make([dynamic]Handoff_Transition,retain)}
        if idx.handoffs.allocator.procedure==nil { idx.handoffs=make([dynamic]Handoff_Route,retain) }
        append(&idx.handoffs,route)
    }
    for op in ops {
        if cleanup_stopping(idx) { return }
        i,ok:=routes[op.key]; if !ok { continue }; s.route=&idx.handoffs[i]
        body:=handoff_body(&s,op.site.entry)
        #partial switch op.kind {
        case .Send:
            handoff_worker_roles(&s,op,ops[:],routes,workers)
            value:=source_slice(body.file,op.payload)
            if !handoff_origin(&s,body,op.payload,op.call,value,0) {
                handoff_add(&s,.Prepare,.Unresolved,fmt.tprintf("The sender supplies %s. Its storage origin was not established.",value),op.site)
            }
            handoff_add(&s,.Sent,.Send,fmt.tprintf("%s supplies %s. On success the queue holds the value for the receiver, including responsibility for any owned members. Borrowed storage retains its original owner.",b.catalog.entries[body.entry].name,value),op.site)
            handoff_failure(&s,body,op)
        case .Receive:
            value:=handoff_result(body,op.call,0); drain,closed_worker:=false,false
            if launch,ok:=workers[op.site.entry]; ok {
                handoff_add(&s,.Received,.Worker,fmt.tprintf("Worker %s receives this channel's payload.",b.catalog.entries[op.site.entry].name),op.site,launch)
            }
            for other in ops {
                if other.key!=op.key || (other.kind!=.Close && other.kind!=.Destroy) { continue }
                for loop in body.loops {
                    if !handoff_inside(op.call,loop) { continue }
                    if other.kind==.Close && body.entry in workers && strings.has_suffix(op.site.label,".recv") { closed_worker=true }
                    if other.site.entry==op.site.entry && (handoff_visible(body,loop,other.call) || handoff_visible(body,other.call,loop)) { drain=true }
                }
            }
            handoff_add(&s,.Received,.Receive,fmt.tprintf("On successful receive %s takes the queued value%s.",b.catalog.entries[body.entry].name,fmt.tprintf(" as %s",value) if value!="" && value!="_" else ""),op.site)
            if !handoff_consume(&s,body,op.call,value,drain,0,closed_worker) {
                handoff_add(&s,.Received,.Unresolved,"The payload leaves the queue. Its subsequent ownership or cleanup could not be traced.",op.site)
            }
            for reset in idx.resets {
                if reset.site.entry==op.site.entry && reset.site.label=="context.temp_allocator" {
                    handoff_add(&s,.Received,.Scratch_End,"This receiver resets temporary storage. References into that scratch expire at the reset.",reset.site,op.site)
                }
            }
        case .Close,.Destroy:
            detail:="Closes this channel to sends. Buffered payloads can still be received." if op.kind==.Close else "Destroys the channel storage. Element cleanup requires a separate witness."
            handoff_add(&s,.Shutdown,op.kind,cat(detail,handoff_condition(body,op.call)),op.site)
            for event in idx.async_events {
                if event.site.entry==op.site.entry && event.kind==.Join && !strings.has_suffix(event.site.label,".destroy") {
                    handoff_add(&s,.Shutdown,.Join,"This procedure waits for the indicated thread during channel teardown.",event.site)
                }
            }
        }
    }
    for &route in idx.handoffs {
        s.route=&route; anchor:=route.transitions[0].site
        present:[Handoff_Stage]bool
        drained:=false
        for row in route.transitions {
            present[row.stage]=true
            if row.stage==.Shutdown && row.kind==.Release { drained=true }
        }
        if present[.Shutdown] && !drained {
            handoff_add(&s,.Shutdown,.Unresolved,"Channel teardown was found. Cleanup of outstanding payloads during shutdown was not established.",anchor)
        }
        missing:=[Handoff_Stage]string{.Prepare="No producer was linked to this channel.",.Sent="No successful-send site was linked to this channel.",
            .Failed="No matching sender failure path was found.",.Received="No matching receiver was found.",.Discard="No separate payload discard or cleanup was traced.",
            .Shutdown="Shutdown of this channel was not traced."}
        for stage in Handoff_Stage { if !present[stage] { handoff_add(&s,stage,.Unresolved,missing[stage],anchor) } }
        slice.sort_by(route.transitions[:],proc(a,b:Handoff_Transition)->bool {
            if a.stage!=b.stage { return a.stage<b.stage }
            if a.site.source.file!=b.site.source.file { return a.site.source.file<b.site.source.file }
            if a.site.source.offset!=b.site.source.offset { return a.site.source.offset<b.site.source.offset }
            if a.kind!=b.kind { return a.kind<b.kind }
            return a.detail<b.detail
        })
    }
}

