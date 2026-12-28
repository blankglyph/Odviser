package engine

import "core:fmt"
import ast "core:odin/ast"
import "core:strings"

Body_When_Choice :: enum { Unknown, Yes, No }

// A procedure is analyzed before specialization. Both explicit $flag inputs
// and inferred names in types like Config($flag) are unknown constants.
body_generic_names :: proc(file:^ast.File,value:^ast.Expr) -> (names:[dynamic]string) {
    if value==nil { return }
    lit,ok:=value.derived.(^ast.Proc_Lit)
    if !ok || lit.type==nil || !strings.contains(source_slice(file,lit.type),"$") { return }
    visit :: proc(v:^ast.Visitor,node:^ast.Node) -> ^ast.Visitor {
        if node==nil { return nil }
        if param,ok:=node.derived.(^ast.Poly_Type); ok && param.type!=nil {
            append((^[dynamic]string)(v.data),param.type.name)
        }
        return v
    }
    visitor:=ast.Visitor{visit=visit,data=&names}
    ast.walk(&visitor,lit.type.params)
    return
}

body_bind_generic_names :: proc(b:^Body_Projection,value:^ast.Expr) {
    names:=body_generic_names(b.entry.file,value); defer delete(names)
    for name in names { append(&b.bindings,Body_Binding{name=name,frame=b.frame,constant=true}) }
}

// A conditional or ambiguous package declaration can hide a predeclared
// name even when body_symbol cannot identify a unique active declaration.
body_when_package_name :: proc(b:^Body_Projection,name:string) -> bool {
    if b.catalog==nil || b.entry==nil { return false }
    key:=Catalog_Name{b.entry.package_path,name}
    return key in b.catalog.navigation.names
}

body_when_target_test :: proc(b:^Body_Projection,subject,member:^ast.Expr) -> Body_When_Choice {
    id:=name_of(subject)
    if id!="ODIN_OS" && id!="ODIN_ARCH" || member==nil { return .Unknown }
    if _,local:=body_binding(b,id); local || body_when_package_name(b,id) || body_symbol(b,subject)!=nil { return .Unknown }
    selector,ok:=member.derived.(^ast.Implicit_Selector_Expr); if !ok { return .Unknown }
    os,arch:=fmt.tprintf("%v",ODIN_OS),fmt.tprintf("%v",ODIN_ARCH)
    if b.catalog!=nil && b.catalog.build_target!="" {
        target:=b.catalog.build_target; split:=strings.index_byte(target,'_')
        if split<0 { return .Unknown }
        os,arch=target[:split],target[split+1:]
        if abi:=strings.index_byte(arch,'_'); abi>=0 { arch=arch[:abi] }
    }
    target:=os if id=="ODIN_OS" else arch
    return .Yes if strings.equal_fold(target,name_of(selector.field)) else .No
}

// Only mark an arm selected when its constant value is known in this build.
// Generic specializations and other unevaluated conditions keep both arms.
body_when_choice :: proc(b:^Body_Projection,expr:^ast.Expr,depth:=0) -> Body_When_Choice {
    inner:=ast.unparen_expr(expr); if inner==nil || depth>24 { return .Unknown }
    #partial switch n in inner.derived {
    case ^ast.Ident,^ast.Selector_Expr:
        name:=name_of(inner)
        resolver:=b^
        if binding,ok:=body_binding(b,name); name!="" && ok {
            resolver.frame=binding.frame; return body_when_choice(&resolver,binding.constant_expr,depth+1)
        }
        if entry:=body_symbol(b,inner); entry!=nil {
            if entry.kind!=.Constant { return .Unknown }
            resolver.frame= -1; resolver.entry=entry; return body_when_choice(&resolver,entry.value,depth+1)
        }
        if name=="true" || name=="false" {
            if body_when_package_name(b,name) { return .Unknown }
            return .Yes if name=="true" else .No
        }
    case ^ast.Unary_Expr:
        if n.op.text=="!" {
            choice:=body_when_choice(b,n.expr,depth+1)
            if choice!=.Unknown { return .No if choice==.Yes else .Yes }
        }
    case ^ast.Binary_Expr:
        op:=n.op.text
        if op=="==" || op=="!=" {
            choice:=body_when_target_test(b,n.left,n.right)
            if choice==.Unknown { choice=body_when_target_test(b,n.right,n.left) }
            if choice!=.Unknown { return .Yes if (choice==.Yes)==(op=="==") else .No }
        }
        if op!="&&" && op!="||" && op!="==" && op!="!=" { return .Unknown }
        a:=body_when_choice(b,n.left,depth+1)
        if op=="&&" && a==.No || op=="||" && a==.Yes { return a }
        c:=body_when_choice(b,n.right,depth+1)
        if op=="&&" { if a==.No || c==.No { return .No }; if a==.Yes && c==.Yes { return .Yes } }
        if op=="||" { if a==.Yes || c==.Yes { return .Yes }; if a==.No && c==.No { return .No } }
        if (op=="==" || op=="!=") && a!=.Unknown && c!=.Unknown { return .Yes if (a==c)==(op=="==") else .No }
    case ^ast.Call_Expr:
        if directive,ok:=n.expr.derived.(^ast.Basic_Directive); ok && directive.name=="config" && len(n.args)==2 && b.catalog!=nil {
            for define in b.catalog.build_defines {
                split:=strings.index_byte(define,'=')
                if split>=0 && define[:split]==name_of(n.args[0]) {
                    value:=define[split+1:]
                    if value=="true" { return .Yes }; if value=="false" { return .No }; return .Unknown
                }
            }
            return body_when_choice(b,n.args[1],depth+1)
        }
    }
    return .Unknown
}

Body_When_Arm :: struct { bindings:[dynamic]Body_Binding, last_defer:Id, terminates:bool }

body_when_arm :: proc(b:^Body_Projection,scope:Id,stmt:^ast.Stmt) -> Body_When_Arm {
    arm:=Body_When_Arm{last_defer=b.last_defer}
    if stmt==nil { return arm }
    previous:=body_child_frame(b,scope); defer { b.frame=previous }
    previous_defer:=b.last_defer; defer { b.last_defer=previous_defer }
    start:=len(b.bindings); body_scope_init(b,scope)
    // Odin splices the selected statement list into its enclosing lexical
    // block. A separate canvas isolates the alternatives while exploring.
    if block,ok:=stmt.derived.(^ast.Block_Stmt); ok {
        body_predeclare_constants(b,block)
        for child in block.stmts { body_statement(b,child,scope) }
    } else { body_statement(b,stmt,scope) }
    for binding in b.bindings[start:] {
        if binding.frame==b.frame && binding.declaration!=0 { append(&arm.bindings,binding) }
    }
    arm.last_defer=b.last_defer; arm.terminates=b.cursors[scope].previous==0
    return arm
}

body_when :: proc(b:^Body_Projection,l:^Body_Layout,n:^ast.When_Stmt) {
    choice:=body_when_choice(b,n.cond)
    id:=body_node(b,l.scope,.When,"Compile-time When","",n)
    body_execution_sockets(b,id)
    body_default_input(b,id,"condition","bool",source_slice(b.entry.file,n.cond))
    condition:=create_scope(b.project,b.graph,l.scope,id,"Compile-time condition")
    node_by_id(b.graph,id).when_condition_scope=condition
    values:=body_value_scope(b,condition,n.cond,"bool",0); delete(values)
    yes:=create_scope(b.project,b.graph,l.scope,id,"When true")
    no:Id; if n.else_stmt!=nil { no=create_scope(b.project,b.graph,l.scope,id,"Otherwise") }
    node:=node_by_id(b.graph,id); node.body_scope=yes; node.else_scope=no
    switch choice {
    case .Yes: node.operation="Condition is true"
    case .No: node.operation="Condition is false"
    case .Unknown: node.operation="Depends on compile-time values"
    }
    body_exec(b,l.scope,id)
    a:=body_when_arm(b,yes,n.body); defer delete(a.bindings)
    c:=body_when_arm(b,no,n.else_stmt); defer delete(c.bindings)
    term:=a.terminates && c.terminates
    if choice!=.Unknown {
        selected:=a if choice==.Yes else c; term=selected.terminates
        b.last_defer=selected.last_defer
        for item in selected.bindings {
            binding:=item; binding.frame=b.frame; append(&b.bindings,binding)
            append(&node_by_id(b.graph,id).when_declarations,Parameter{id=binding.declaration,name=binding.name,type_name=binding.type_name})
        }
    } else {
        // A common name may have different declarations across specializations.
        // Bind later Reads to the When card and retain only agreed types.
        seen:=make(map[string]bool); defer delete(seen)
        for arm,i in ([2]Body_When_Arm{a,c}) { for item in arm.bindings {
            if seen[item.name] { continue }; seen[item.name]=true
            merged:=Body_Binding{name=item.name,type_name="?",frame=b.frame,declaration=id}
            if i==0 { for other in c.bindings { if other.name==item.name {
                if item.type_name==other.type_name { merged.type_name=item.type_name }
                merged.constant=item.constant && other.constant; merged.addressable=item.addressable && other.addressable
                break
            } } }
            append(&b.bindings,merged); _=body_output(b,id,merged.name,merged.type_name,0)
            append(&node_by_id(b.graph,id).when_declarations,Parameter{id=id,name=merged.name,type_name=merged.type_name})
        } }
    }
    if term { cursor:=b.cursors[l.scope]; cursor.previous=0; b.cursors[l.scope]=cursor }
    body_place(b,l,id,0)
}
