package engine

import "core:fmt"
import ast "core:odin/ast"

// A literal is a separate lexical body. Its display name can repeat, while
// its file and token offset identify the body on cold and cached catalogs.
catalog_literal_key :: proc(file:^ast.File,node:^ast.Node) -> string {
    return fmt.aprintf("%s::@proc:%d",file.fullpath,node.pos.offset)
}
Catalog_Literal :: struct { node:^ast.Proc_Lit, name:string }
Catalog_Literal_Walk :: struct {
    file:^ast.File, parent:string, names:map[^ast.Node]string, found:^[dynamic]Catalog_Literal,
}
catalog_literal_visit :: proc(v:^ast.Visitor,node:^ast.Node)->^ast.Visitor {
    if node==nil { return nil }
    walk:=(^Catalog_Literal_Walk)(v.data)
    bind :: proc(w:^Catalog_Literal_Walk,lhs,rhs:[]^ast.Expr) {
        for x,i in rhs {
            if i>=len(lhs) { break }
            expr:=ast.unparen_expr(x)
            if _,literal:=expr.derived.(^ast.Proc_Lit); literal { w.names[expr]=source_slice(w.file,lhs[i]) }
        }
    }
    #partial switch n in node.derived {
    case ^ast.Value_Decl: bind(walk,n.names,n.values)
    case ^ast.Assign_Stmt: bind(walk,n.lhs,n.rhs)
    case ^ast.Field_Value:
        x:=ast.unparen_expr(n.value)
        if _,literal:=x.derived.(^ast.Proc_Lit); literal { walk.names[x]=source_slice(walk.file,n.field) }
    case ^ast.Proc_Lit:
        if n.body==nil { return nil }
        label:=walk.names[node]
        if label=="" { label=fmt.aprintf("proc@%d:%d",node.pos.line,node.pos.column) }
        name:=cat(walk.parent,".",label)
        append(walk.found,Catalog_Literal{n,name})
        parent:=walk.parent; walk.parent=name
        ast.walk(v,n.type); ast.walk(v,n.body)
        walk.parent=parent
        return nil
    }
    return v
}
catalog_literals :: proc(file:^ast.File,name:string,value:^ast.Expr) -> [dynamic]Catalog_Literal {
    found:=[dynamic]Catalog_Literal{}
    if value==nil { return found }
    walk:=Catalog_Literal_Walk{file=file,parent=name,found=&found}
    visitor:=ast.Visitor{visit=catalog_literal_visit,data=&walk}
    if top,ok:=value.derived.(^ast.Proc_Lit); ok {
        ast.walk(&visitor,top.type)
        if top.body!=nil { ast.walk(&visitor,top.body) }
    } else { ast.walk(&visitor,value) }
    delete(walk.names)
    return found
}
index_catalog_literals :: proc(c:^Catalog,file:^ast.File,first:int) {
    end:=len(c.entries)
    for i in first..<end {
        parent:=c.entries[i]
        literals:=catalog_literals(file,parent.name,parent.value)
        for literal in literals {
            n:=literal.node
            entry:=Catalog_Entry{key=catalog_literal_key(file,n),name=literal.name,package_name=parent.package_name,
                package_path=parent.package_path,kind=.Procedure,source=location(n),file=file,value=n,body=n.body,
                params=signature_params(file,n.type.params),results=signature_params(file,n.type.results),
                signature=cat(literal.name," :: ",source_slice(file,n.type)),active=parent.active,conditional=parent.conditional,
                nested_literal=true}
            append(&c.entries,entry)
        }
        delete(literals)
    }
}
