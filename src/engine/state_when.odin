package engine

import ast "core:odin/ast"

// Local constants are visible throughout their block and to nested
// procedures. A name with no known value still shadows the outer scope.
State_Constant :: struct {
    value:^ast.Expr,
    procedure:^Catalog_Entry,
    pending:bool,
}
State_Constant_Scope :: struct {
    parent:^State_Constant_Scope,
    names:map[string]State_Constant,
}

// Nested procedures inherit compile-time inputs from their declaration scope.
state_procedure_constants :: proc(b:^State_Builder,entry:^Catalog_Entry) -> ^State_Constant_Scope {
    parent:=b.literal_scopes[entry.value] if entry.nested_literal else nil
    names:=body_generic_names(entry.file,entry.value); defer delete(names)
    if len(names)==0 { return parent }
    scope:=new(State_Constant_Scope)
    scope.parent=parent
    for name in names { scope.names[name]={} }
    return scope
}

// Reuse the build target, #config and boolean expression evaluator. Retain
// frame boundaries so a constant initializer resolves names in its own
// scope, even when the point of use shadows one of them.
state_when_choice :: proc(r:^State_Reader,cond:^ast.Expr) -> Body_When_Choice {
    b:=Body_Projection{catalog=r.b.c,entry=r.entry,frame= -1}
    defer delete(b.bindings)
    defer delete(b.frames)
    for scope:=r.constants; scope!=nil; scope=scope.parent {
        frame:=len(b.frames)
        append(&b.frames,Body_Frame{parent=frame+1 if scope.parent!=nil else -1})
        for name,c in scope.names {
            append(&b.bindings,Body_Binding{name=name,frame=frame,constant=true,constant_expr=c.value})
        }
        b.frame=0
    }
    return body_when_choice(&b,cond)
}

// A when arm contributes declarations to its enclosing scope. Reserve
// conditional names before choosing any arm, including forward references.
state_predeclare :: proc(r:^State_Reader,statements:[]^ast.Stmt,parent:^State_Constant_Scope) {
    reserved:[dynamic]string
    defer delete(reserved)
    state_collect_constants(r,statements,parent,.Collect,&reserved)
    if len(reserved)==0 { return }
    for stmt in statements {
        if stmt==nil { continue }
        if _,ok:=stmt.derived.(^ast.When_Stmt); ok {
            state_collect_constants(r,{stmt},parent,.Select,&reserved)
        }
    }
    for name in reserved {
        if r.constants.names[name].pending { delete_key(&r.constants.names,name) }
    }
}

State_Constant_Pass :: enum { Collect, Reserve, Select, Uncertain }

state_collect_constants :: proc(r:^State_Reader,statements:[]^ast.Stmt,parent:^State_Constant_Scope,pass:State_Constant_Pass,reserved:^[dynamic]string) {
    for stmt in statements {
        if stmt==nil { continue }
        #partial switch n in stmt.derived {
        case ^ast.When_Stmt:
            choice:=Body_When_Choice.Unknown
            if pass==.Select { choice=state_when_choice(r,n.cond) }
            next:=pass
            if pass==.Collect { next=.Reserve }
            if pass==.Select && choice==.Unknown { next=.Uncertain }
            for arm,i in ([2]^ast.Stmt{n.body,n.else_stmt}) {
                if arm==nil || i==0 && choice==.No || i==1 && choice==.Yes { continue }
                children:=[]^ast.Stmt{arm}
                if block,ok:=arm.derived.(^ast.Block_Stmt); ok { children=block.stmts }
                state_collect_constants(r,children,parent,next,reserved)
            }
        case ^ast.Value_Decl:
            if n.is_mutable { continue }
            if r.constants==parent {
                r.constants=new(State_Constant_Scope)
                r.constants.parent=parent
            }
            d:^Catalog_Entry
            if lit:=state_local_procedure(n); lit!=nil && pass!=.Reserve {
                r.b.literal_scopes[lit]=r.constants
                state_deferred_declaration(r.b,n)
                if pass!=.Uncertain && lit.type!=nil && !lit.type.generic {
                    d=r.b.c.navigation.active[catalog_literal_key(r.entry.file,lit)]
                }
            }
            for token,i in n.names {
                name:=name_of(token)
                if pass==.Reserve {
                    if name in r.constants.names { continue }
                    append(reserved,name)
                }
                c:=State_Constant{procedure=d,pending=pass==.Reserve}
                if (pass==.Collect || pass==.Select) && len(n.names)==len(n.values) { c.value=n.values[i] }
                r.constants.names[name]=c
            }
        }
    }
}
