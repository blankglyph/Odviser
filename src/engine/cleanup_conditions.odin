package engine

import ast "core:odin/ast"

// A small ordered decision diagram for release guards. Each variable is a
// boolean parameter or a test in one invocation. Negation flips the sign.
// Unknown is also a leaf, so substituting an opaque argument preserves both
// outcomes without equating two unrelated unknown values.
Cleanup_Predicate :: distinct int
GUARD_TRUE :: Cleanup_Predicate(1)
GUARD_FALSE :: -GUARD_TRUE
GUARD_UNKNOWN :: Cleanup_Predicate(0)
Cleanup_Decision :: struct { variable:int, low,high:Cleanup_Predicate }
Cleanup_Conditions :: struct {
    nodes:[dynamic]Cleanup_Decision,
    sizes:[dynamic]u8, // saturated decision-tree size for widening loop-carried conditions
    intern:map[Cleanup_Decision]Cleanup_Predicate,
    conjunctions:map[[2]Cleanup_Predicate]Cleanup_Predicate,
    limited:bool,
    // Only the shared index uses the extension. Query-local diagrams
    // already own their full budget and must honor their witness limit.
    partitioned:bool,
    reserve:map[int]Cleanup_Guard_Reserve,
    work:^int `memory_cache:"transient"`, work_limit:int, // optional shared budget for an interactive witness
}
cleanup_decision :: proc(c:^Cleanup_Conditions,variable:int,low,high:Cleanup_Predicate) -> Cleanup_Predicate {
    if low==high { return low }
    if low<0 || low==0 && high<0 { return -cleanup_decision(c,variable,-low,-high) }
    node:=Cleanup_Decision{variable,low,high}
    if result,ok:=c.intern[node]; ok { return result }
    if len(c.nodes)>=CLEANUP_DECISIONS && !cleanup_guard_admit(c,variable,false) {
        bench_add(.condition_node_rejections,1); c.limited=true; return GUARD_UNKNOWN
    }
    result:=Cleanup_Predicate(len(c.nodes)+2)
    size:=1
    for child in ([2]Cleanup_Predicate{low,high}) { if abs(child)>1 { size+=int(c.sizes[int(abs(child))-2]) } }
    append(&c.sizes,u8(min(size,255)))
    append(&c.nodes,node); c.intern[node]=result
    return result
}
cleanup_decision_at :: proc(c:^Cleanup_Conditions,p:Cleanup_Predicate) -> Cleanup_Decision {
    if abs(p)<=1 { return {min(int),p,p} }
    n:=c.nodes[int(abs(p))-2]
    if p<0 { n.low= -n.low; n.high= -n.high }
    return n
}
cleanup_and :: proc(c:^Cleanup_Conditions,a,b:Cleanup_Predicate) -> Cleanup_Predicate {
    if a==GUARD_FALSE || b==GUARD_FALSE { return GUARD_FALSE }
    if a==GUARD_TRUE || a==b { return b }
    if b==GUARD_TRUE { return a }
    key:=[2]Cleanup_Predicate{min(a,b),max(a,b)}
    if result,ok:=c.conjunctions[key]; ok { return result }
    if c.work!=nil {
        if c.work^>=c.work_limit { bench_add(.condition_work_rejections,1); c.limited=true; return GUARD_UNKNOWN }
        c.work^+=1
    }
    l:=cleanup_decision_at(c,a); r:=cleanup_decision_at(c,b)
    // Newer tests wrap the existing path. Using this order lets successive
    // switch arms and nested branches share the whole earlier path.
    root:=max(l.variable,r.variable)
    if len(c.conjunctions)>=CLEANUP_CONJUNCTIONS && !cleanup_guard_admit(c,root,true) {
        bench_add(.conjunction_rejections,1); c.limited=true; return GUARD_UNKNOWN
    }
    if l.variable!=root { l.low=a; l.high=a }
    if r.variable!=root { r.low=b; r.high=b }
    low:=cleanup_and(c,l.low,r.low); high:=cleanup_and(c,l.high,r.high)
    result:=cleanup_decision(c,root,low,high); c.conjunctions[key]=result
    return result
}
cleanup_or :: proc(c:^Cleanup_Conditions,a,b:Cleanup_Predicate) -> Cleanup_Predicate { return -cleanup_and(c,-a,-b) }
cleanup_choose :: proc(c:^Cleanup_Conditions,test,yes,no:Cleanup_Predicate) -> Cleanup_Predicate {
    if yes==no { return yes }
    return cleanup_or(c,cleanup_and(c,test,yes),cleanup_and(c,-test,no))
}

// Rebuild a callee's guard in the caller's variables. A local callee test
// has no supplied argument and therefore becomes unknown at the boundary.
cleanup_substitute_guard :: proc(b:^Cleanup_Builder,p:Cleanup_Predicate,call:int,memo:^map[Cleanup_Predicate]Cleanup_Predicate) -> Cleanup_Predicate {
    return cleanup_bind_guard(&b.index.conditions,b.boolean_args,p,call,memo)
}
cleanup_bind_guard :: proc(c:^Cleanup_Conditions,bindings:map[[2]int]Cleanup_Predicate,p:Cleanup_Predicate,call:int,
                          memo:^map[Cleanup_Predicate]Cleanup_Predicate) -> Cleanup_Predicate {
    if abs(p)<=1 { return p }
    if v,ok:=memo^[p]; ok { return v }
    node:=cleanup_decision_at(c,p); actual:=bindings[{call,node.variable}]
    if actual==GUARD_TRUE { return cleanup_bind_guard(c,bindings,node.high,call,memo) }
    if actual==GUARD_FALSE { return cleanup_bind_guard(c,bindings,node.low,call,memo) }
    low:=cleanup_bind_guard(c,bindings,node.low,call,memo); high:=cleanup_bind_guard(c,bindings,node.high,call,memo)
    result:=cleanup_choose(c,actual,high,low)
    memo^[p]=result
    return result
}

cleanup_guarded_expr :: proc(r:^Cleanup_Reader,x:^ast.Expr,test:Cleanup_Predicate,hint:="",read:=true) -> Cleanup_Value {
    previous:=r.guard
    r.guard=cleanup_and(&r.b.index.conditions,previous,test)
    defer { r.guard=previous }
    if r.guard==GUARD_FALSE { return {} }
    return cleanup_expr(r,x,hint,read)
}

// Display the caller's own parameter name when the guard reduces to one
// boolean test. Compound or opaque predicates retain their source locations.
cleanup_guard_parameter :: proc(idx:^Cleanup_Index,c:^Catalog,site:Cleanup_Site) -> string {
    if abs(site.guard)<=1 { return "" }
    n:=cleanup_decision_at(&idx.conditions,site.guard)
    formal,ok:=idx.release_params[n.variable]
    if !ok || formal[0]!=site.entry { return "" }
    name:=c.entries[formal[0]].params[formal[1]].name
    if n.low==GUARD_FALSE && n.high==GUARD_TRUE { return name }
    if n.low==GUARD_TRUE && n.high==GUARD_FALSE { return cat("!",name) }
    return ""
}
cleanup_block_constants :: proc(r:^Cleanup_Reader,stmts:[]^ast.Stmt) {
    scope:=r.when_scope
    first:=len(scope.bindings)
    for stmt in stmts {
        if decl,ok:=stmt.derived.(^ast.Value_Decl); ok && !decl.is_mutable && len(decl.names)==len(decl.values) {
            for expr,i in decl.values {
                name:=name_of(decl.names[i])
                append(&scope.bindings,Body_Binding{name=name,frame=scope.frame,constant=true,constant_expr=expr})
                if _,ok:=ast.unparen_expr(expr).derived.(^ast.Proc_Lit); ok {
                    slot:=cleanup_id(r.b.index); r.names[name]=slot
                    r.values[slot]={value=cleanup_proc_value(r,expr)}
                }
            }
        }
    }
    // Local procedure declarations are visible throughout the block, including
    // at calls before their declaration and in a group declared before a member.
    for binding in scope.bindings[first:] {
        if group,ok:=ast.unparen_expr(binding.constant_expr).derived.(^ast.Proc_Group); ok {
            slot:=cleanup_id(r.b.index); r.names[binding.name]=slot
            if len(group.args)==1 { r.values[slot]={value=cleanup_expr(r,group.args[0],"",false)} }
            else {
                e:=&r.b.catalog.entries[r.entry]
                ref:=Cleanup_Callee{key=catalog_literal_key(e.file,group)}
                r.b.local_groups[slot]={ref,binding.constant_expr,cleanup_overload_members(r.b,e,group,"",r)}
            }
        }
    }
    for binding in scope.bindings[first:] {
        x:=ast.unparen_expr(binding.constant_expr)
        #partial switch _ in x.derived { case ^ast.Ident,^ast.Selector_Expr: case: continue }
        ref:=cleanup_reader_callee(r,x)
        group:=r.b.local_groups[r.names[name_of(x)]]
        if group.members==nil {
            decl,members:=cleanup_declared_group(r.b,ref); if members==nil { continue }
            group.members=cleanup_overload_members(r.b,decl,members,ref.api)
        }
        group.ref=ref; group.expr=binding.constant_expr
        slot:=cleanup_id(r.b.index); r.names[binding.name]=slot; r.b.local_groups[slot]=group
    }
}

// The catalog retains declarations from every compile-time arm for browsing.
// Evaluate their enclosing whens before indexing bodies and resolving duplicate
// procedure names for the selected build.
cleanup_declaration_choices :: proc(c:^Catalog) -> map[Source_Location]Body_When_Choice {
    choices:=make(map[Source_Location]Body_When_Choice)
    seen:=make(map[^ast.File]bool)
    visit :: proc(scope:^Body_Projection,stmt:^ast.Stmt,choice:Body_When_Choice,choices:^map[Source_Location]Body_When_Choice) {
        if stmt==nil { return }
        #partial switch n in stmt.derived {
        case ^ast.When_Stmt:
            selected:=body_when_choice(scope,n.cond) if choice!=.No else Body_When_Choice.Unknown
            yes,no:=choice,choice
            switch selected {
            case .Yes: no=.No
            case .No: yes=.No
            case .Unknown: if choice!=.No { yes=.Unknown; no=.Unknown }
            }
            visit(scope,n.body,yes,choices); visit(scope,n.else_stmt,no,choices)
        case ^ast.Block_Stmt: for child in n.stmts { visit(scope,child,choice,choices) }
        case ^ast.Foreign_Block_Decl: visit(scope,n.body,choice,choices)
        case ^ast.Value_Decl: choices^[location(n)]=choice
        }
    }
    for &entry in c.entries {
        if !entry.project_source || !entry.active || !entry.conditional || entry.file==nil || seen[entry.file] { continue }
        seen[entry.file]=true
        scope:=Body_Projection{catalog=c,entry=&entry,frame= -1}
        for stmt in entry.file.decls { if _,ok:=stmt.derived.(^ast.When_Stmt); ok { visit(&scope,stmt,.Yes,&choices) } }
    }
    return choices
}
