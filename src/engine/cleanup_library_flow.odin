package engine

import ast "core:odin/ast"

// Each live path carries the reaching definitions of local names. A return
// consumes its path, so subsequent statements see only paths that fall through.
Library_Shadow :: struct { parent:^Library_Shadow, name:string, old:Cleanup_Library_Origin, existed:bool }
Library_Path :: struct { bindings:map[string]Cleanup_Library_Origin, shadow:^Library_Shadow, guard:Cleanup_Predicate }
Library_Flow :: struct {
    b:^Cleanup_Builder, entry:^Catalog_Entry, api:string, model:Cleanup_Library,
    formals:map[int]int, fresh:Cleanup_Library_Origin, steps,returns,releases:int,
}

library_fork :: proc(path:Library_Path) -> Library_Path {
    copy:=path
    copy.bindings=make(map[string]Cleanup_Library_Origin,len(path.bindings))
    for k,v in path.bindings { copy.bindings[k]=v }
    return copy
}

library_same_bindings :: proc(a,b:Library_Path) -> bool {
    if a.shadow!=b.shadow || len(a.bindings)!=len(b.bindings) { return false }
    for k,v in a.bindings { if other,ok:=b.bindings[k]; !ok || other!=v { return false } }
    return true
}

library_pop :: proc(path:^Library_Path,mark:^Library_Shadow) {
    for path.shadow!=mark {
        s:=path.shadow
        if s.existed { path.bindings[s.name]=s.old } else { delete_key(&path.bindings,s.name) }
        path.shadow=s.parent
    }
}

library_condition :: proc(f:^Library_Flow,p:^Library_Path,x:^ast.Expr) -> Cleanup_Predicate {
    idx:=f.b.index
    #partial switch n in ast.unparen_expr(x).derived {
    case ^ast.Unary_Expr: if n.op.text=="!" { return -library_condition(f,p,n.expr) }
    case ^ast.Ident:
        if from,bound:=p.bindings[n.name]; bound {
            if from.kind==.Argument {
                id,ok:=f.formals[from.position]
                if !ok { id=cleanup_id(idx); f.formals[from.position]=id; f.model.variables[id]=from.position }
                return cleanup_decision(&idx.conditions,id,GUARD_FALSE,GUARD_TRUE)
            }
        } else if n.name=="true" { return GUARD_TRUE } else if n.name=="false" { return GUARD_FALSE }
    }
    cleanup_library_uses(x,&p.bindings,&f.model.opaque_params,opaque_call=true)
    id:=cleanup_id(idx); f.model.variables[id]= -1
    return cleanup_decision(&idx.conditions,id,GUARD_FALSE,GUARD_TRUE)
}

// Bind a dependency's branch predicates to this invocation. Two calls with
// unknown inputs must not share the same local decision.
library_call_guards :: proc(r:^Cleanup_Reader,n:^ast.Call_Expr,e:^Catalog_Entry,m:Cleanup_Library,args:[]Cleanup_Value) -> (fresh,released:Cleanup_Predicate) {
    if !m.guarded { return GUARD_UNKNOWN,GUARD_TRUE }
    if len(m.variables)==0 { return m.fresh_guard,m.release_guard }
    c:=&r.b.index.conditions
    bindings:=make(map[[2]int]Cleanup_Predicate,r.b.scratch)
    for variable,formal in m.variables {
        value:=GUARD_UNKNOWN
        if formal>=0 {
            pos:=cleanup_argument_index(n.args,e.params[formal].name,formal)
            if pos>=0 { value=args[pos].predicate }
        }
        if value==GUARD_UNKNOWN { value=cleanup_decision(c,cleanup_id(r.b.index),GUARD_FALSE,GUARD_TRUE) }
        bindings[{0,variable}]=value
    }
    memo:=make(map[Cleanup_Predicate]Cleanup_Predicate,r.b.scratch)
    return cleanup_bind_guard(c,bindings,m.fresh_guard,0,&memo),cleanup_bind_guard(c,bindings,m.release_guard,0,&memo)
}

// Save the summary only when every reachable return is representable. Bounds
// keep a large dependency from turning branch enumeration into unbounded work.
cleanup_library_body :: proc(b:^Cleanup_Builder,e:^Catalog_Entry,api:string,defaults:[]string,info:^Cleanup_Library) {
    if e.body==nil { return }
    context.allocator=b.work
    f:=Library_Flow{b=b,entry=e,api=api,model=info^}
    f.model.fresh_guard=GUARD_FALSE; f.model.release_guard=GUARD_FALSE
    p:=Library_Path{guard=GUARD_TRUE}
    for param,i in e.params { p.bindings[param.name]={.Argument,i,false,nil} }
    for result in e.results { if result.name!="" { p.bindings[result.name]={} } }
    live:[dynamic]Library_Path
    if !library_statement(&f,p,e.body,&live) || len(e.results)>0 && len(live)>0 { return }
    if f.model.fresh {
        pos:=f.fresh.position
        f.model.position=pos; f.model.name=""
        f.model.default_value="context.temp_allocator" if f.fresh.temp else "context.allocator"
        if pos>=0 { f.model.name=e.params[pos].name; f.model.default_value=defaults[pos] }
    }
    if f.model.alias>0 {
        pos:=f.model.alias-1
        f.model.alias_name=e.params[pos].name; f.model.only_observes_alias=!f.model.opaque_params[pos]
        if !f.model.fresh { f.model.source=f.model.alias_source }
    }
    if f.model.destroy>0 && !f.model.fresh && f.model.alias==0 { f.model.source=f.model.release_source }
    f.model.guarded=true
    info^=f.model
}

library_return :: proc(f:^Library_Flow,p:^Library_Path,n:^ast.Return_Stmt) -> bool {
    f.returns+=1
    e:=f.entry
    if len(e.results)==0 { return true }
    origin:=p.bindings[e.results[0].name]
    if len(n.results)>0 {
        x:=n.results[0]
        origin=cleanup_library_origin(f.b,e,f.api,x,p.bindings)
        if _,call:=ast.unparen_expr(x).derived.(^ast.Call_Expr); call { cleanup_library_uses(x,&p.bindings,&f.model.opaque_params) }
    }
    switch origin.kind {
    case .Fresh:
        if f.model.fresh && (origin.position!=f.fresh.position || origin.temp!=f.fresh.temp) { return false }
        if !f.model.fresh {
            f.model.source=location(origin.at); f.model.allocation_expr=origin.at; f.fresh=origin
        } else if origin.at!=f.model.allocation_expr {
            // Several statements can supply the same allocator contract.
            f.model.source=e.source; f.model.allocation_expr=nil
        }
        f.model.fresh=true
        f.model.fresh_guard=cleanup_or(&f.b.index.conditions,f.model.fresh_guard,p.guard)
    case .Argument,.View:
        alias:=origin.position+1; view:=origin.kind==.View
        if f.model.alias!=0 && (alias!=f.model.alias || view!=f.model.view) { return false }
        f.model.alias=alias; f.model.view=view; f.model.alias_source=location(n)
    case .Unknown: return false
    }
    return true
}

library_assignment :: proc(f:^Library_Flow,p:^Library_Path,lhs,rhs:[]^ast.Expr,declare:bool,assign:=true) -> bool {
    values:=make([]Cleanup_Library_Origin,len(lhs))
    for x,i in rhs {
        if i<len(lhs) && assign && x!=nil { values[i]=cleanup_library_origin(f.b,f.entry,f.api,x,p.bindings) }
        local:=false
        if i<len(lhs) { key:=name_of(lhs[i]); local=key!="" && (declare || key in p.bindings) }
        _,call:=ast.unparen_expr(x).derived.(^ast.Call_Expr)
        if !local || i>=len(values) || values[i].kind!=.Argument && values[i].kind!=.View || call {
            cleanup_library_uses(x,&p.bindings,&f.model.opaque_params,opaque_call=i>=len(values) || values[i].kind==.Unknown)
        }
    }
    for x,i in lhs {
        if _,implicit:=ast.unparen_expr(x).derived.(^ast.Implicit); implicit || cleanup_implicit_context_field(x)!="" { return false }
        key:=name_of(x); if key=="" || key=="_" { continue }
        old,exists:=p.bindings[key]
        if declare {
            shadow:=new(Library_Shadow); shadow^={p.shadow,key,old,exists}; p.shadow=shadow
        } else if !exists { continue } // a global store cannot create a local
        p.bindings[key]=values[i]
    }
    return true
}

library_call_statement :: proc(f:^Library_Flow,p:^Library_Path,x:^ast.Expr) -> bool {
    call,ok:=ast.unparen_expr(x).derived.(^ast.Call_Expr)
    if !ok { cleanup_library_uses(x,&p.bindings,&f.model.opaque_params); return true }
    callee:=cleanup_callee(f.b,f.entry,call.expr,p.bindings,f.api)
    pos:=-1; deletes:=false; source:=location(call); applies:=p.guard
    if target,indexed:=cleanup_library_call(f.b,call,callee); indexed {
        model:=cleanup_library_model(f.b,target,callee.api)
        if model.destroy!=0 {
            formal:=model.destroy-1
            decl:=&f.b.catalog.entries[target]
            pos=cleanup_argument_index(call.args,decl.params[formal].name,formal)
            deletes=model.deletes; source=model.release_source
            if model.release_guard!=GUARD_TRUE {
                bindings:map[[2]int]Cleanup_Predicate
                for variable,i in model.variables {
                    actual:=-1 if i<0 else cleanup_argument_index(call.args,decl.params[i].name,i)
                    if actual>=0 { bindings[{0,variable}]=library_condition(f,p,memory_argument(call.args[actual])) }
                    else {
                        id:=cleanup_id(f.b.index); f.model.variables[id]= -1
                        bindings[{0,variable}]=cleanup_decision(&f.b.index.conditions,id,GUARD_FALSE,GUARD_TRUE)
                    }
                }
                memo:map[Cleanup_Predicate]Cleanup_Predicate
                c:=&f.b.index.conditions
                applies=cleanup_and(c,p.guard,cleanup_bind_guard(c,bindings,model.release_guard,0,&memo))
            }
        }
    } else if (callee.api=="free" || callee.api=="delete") && len(call.args)==1 {
        pos=0; deletes=callee.api=="delete"
    }
    if pos<0 { cleanup_library_uses(x,&p.bindings,&f.model.opaque_params,opaque_call=true); return true }
    if applies==GUARD_FALSE { return true }
    origin:=cleanup_library_origin(f.b,f.entry,f.api,memory_argument(call.args[pos]),p.bindings)
    if origin.kind!=.Argument { return false }
    formal:=origin.position+1
    if f.model.destroy!=0 && (f.model.destroy!=formal || f.model.deletes!=deletes) { return false }
    f.model.destroy=formal; f.model.deletes=deletes; f.model.release_source=source
    f.releases+=1
    f.model.release_guard=cleanup_or(&f.b.index.conditions,f.model.release_guard,applies)
    return true
}

library_block :: proc(f:^Library_Flow,p:Library_Path,stmts:[]^ast.Stmt,out:^[dynamic]Library_Path) -> bool {
    live,next:[dynamic]Library_Path
    append(&live,p)
    for stmt in stmts {
        clear(&next)
        for path in live { if !library_statement(f,path,stmt,&next) { return false } }
        live,next=next,live
        if len(live)==0 { break }
    }
    for &path in live { library_pop(&path,p.shadow); append(out,path) }
    return true
}

// A loop that preserves all incoming bindings and has no return or release
// has the same storage summary for zero, one, or more iterations.
library_loop :: proc(f:^Library_Flow,p:Library_Path,init:^ast.Stmt,cond:^ast.Expr,post,body:^ast.Stmt,locals:[]^ast.Expr) -> bool {
    if cond==nil { return false }
    inner:=library_fork(p)
    initialized:[dynamic]Library_Path
    if !library_statement(f,inner,init,&initialized) || len(initialized)!=1 { return false }
    inner=initialized[0]
    for x in locals {
        key:=name_of(x); if key=="" { return false }
        saved,found:=inner.bindings[key]
        shadow:=new(Library_Shadow); shadow^={inner.shadow,key,saved,found}; inner.shadow=shadow
        inner.bindings[key]={}
    }
    cleanup_library_uses(cond,&inner.bindings,&f.model.opaque_params,opaque_call=true)
    returns,releases:=f.returns,f.releases
    after,exits:[dynamic]Library_Path
    if !library_statement(f,inner,body,&after) { return false }
    for path in after { if !library_statement(f,path,post,&exits) { return false } }
    if len(exits)==0 || returns!=f.returns || releases!=f.releases { return false }
    for &path in exits {
        library_pop(&path,p.shadow)
        if !library_same_bindings(path,p) { return false }
    }
    return true
}

library_statement :: proc(f:^Library_Flow,input:Library_Path,s:^ast.Stmt,out:^[dynamic]Library_Path) -> bool {
    p:=input
    if p.guard==GUARD_FALSE { return true }
    if s==nil { append(out,p); return true }
    f.steps+=1
    if f.steps>2048 || len(out)>=64 { return false }
    #partial switch n in s.derived {
    case ^ast.Block_Stmt: return library_block(f,p,n.stmts,out)
    case ^ast.If_Stmt:
        if n.init!=nil {
            one:[dynamic]Library_Path
            if !library_statement(f,p,n.init,&one) || len(one)!=1 { return false }
            p=one[0]
        }
        test:=library_condition(f,&p,n.cond); c:=&f.b.index.conditions
        yes:=library_fork(p); yes.guard=cleanup_and(c,p.guard,test); p.guard=cleanup_and(c,p.guard,-test)
        start:=len(out)
        if !library_statement(f,yes,n.body,out) || !library_statement(f,p,n.else_stmt,out) { return false }
        for &path in out[start:] { library_pop(&path,input.shadow) }
        if len(out)-start==2 && library_same_bindings(out[start],out[start+1]) {
            out[start].guard=cleanup_or(c,out[start].guard,out[start+1].guard); resize(out,len(out)-1)
        }
        return true
    case ^ast.Switch_Stmt:
        block,ok:=n.body.derived.(^ast.Block_Stmt); if !ok { return false }
        one:[dynamic]Library_Path
        if !library_statement(f,p,n.init,&one) || len(one)!=1 { return false }
        p=one[0]
        if n.cond!=nil { cleanup_library_uses(n.cond,&p.bindings,&f.model.opaque_params,opaque_call=true) }
        start:=len(out); c:=&f.b.index.conditions
        fallback:^ast.Case_Clause
        for stmt in block.stmts {
            arm,ok:=stmt.derived.(^ast.Case_Clause); if !ok { return false }
            if len(arm.list)==0 { fallback=arm; continue }
            match:=GUARD_FALSE
            for x in arm.list {
                if n.cond==nil { match=cleanup_or(c,match,library_condition(f,&p,x)) }
                else {
                    cleanup_library_uses(x,&p.bindings,&f.model.opaque_params,opaque_call=true)
                    id:=cleanup_id(f.b.index); f.model.variables[id]= -1
                    match=cleanup_or(c,match,cleanup_decision(c,id,GUARD_FALSE,GUARD_TRUE))
                }
            }
            child:=library_fork(p); child.guard=cleanup_and(c,p.guard,match)
            if child.guard!=GUARD_FALSE && !library_block(f,child,arm.body,out) { return false }
            p.guard=cleanup_and(c,p.guard,-match)
        }
        if p.guard!=GUARD_FALSE {
            if fallback!=nil { if !library_block(f,p,fallback.body,out) { return false } }
            else { append(out,p) }
        }
        for &path in out[start:] { library_pop(&path,input.shadow) }
        return true
    case ^ast.For_Stmt: if !library_loop(f,p,n.init,n.cond,n.post,n.body,nil) { return false }
    case ^ast.Range_Stmt: if !library_loop(f,p,n.init,n.expr,nil,n.body,n.vals) { return false }
    case ^ast.Return_Stmt: return library_return(f,&p,n)
    case ^ast.Value_Decl: if !library_assignment(f,&p,n.names,n.values,true) { return false }
    case ^ast.Assign_Stmt: if !library_assignment(f,&p,n.lhs,n.rhs,false,n.op.text=="=") { return false }
    case ^ast.Expr_Stmt: if !library_call_statement(f,&p,n.expr) { return false }
    case ^ast.Empty_Stmt:
    case: return false
    }
    append(out,p)
    return true
}
