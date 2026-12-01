package engine

import ast "core:odin/ast"

body_default_input :: proc(b:^Body_Projection,id:Id,label,typ,text:string) {
    node:=node_by_id(b.graph,id)
    add_socket(b.project,&node.inputs,label,typ)
    pin:=&node.inputs[len(node.inputs)-1]; pin.has_default=true; pin.default_value=text
}

body_struct_type :: proc(b:^Body_Projection,l:^Body_Layout,n:^ast.Struct_Type,depth:int) -> Body_Value {
    file:=b.entry.file
    spelling:=source_slice(file,n)
    b.structures[spelling]=n
    id:=body_node(b,l.scope,.StructType,"Struct Type","typeid",n)
    flags:="struct"
    if n.is_raw_union { flags=cat(flags," #raw_union") }
    if n.is_packed { flags=cat(flags," #packed") }
    if n.is_no_copy { flags=cat(flags," #no_copy") }
    if n.is_all_or_none { flags=cat(flags," #all_or_none") }
    if n.is_simple { flags=cat(flags," #simple") }
    node_by_id(b.graph,id).operation=flags
    if n.poly_params!=nil {
        for param in n.poly_params.list { body_default_input(b,id,"parameter","",source_slice(file,param)) }
    }
    alignments:=[3]string{"alignment","min field alignment","max field alignment"}
    for bound,i in ([3]^ast.Expr{n.align,n.min_field_align,n.max_field_align}) {
        if bound!=nil { body_default_input(b,id,alignments[i],"int",source_slice(file,bound)) }
    }
    for clause in n.where_clauses { body_default_input(b,id,"where","bool",source_slice(file,clause)) }
    rank:=0
    if n.fields!=nil { for field in n.fields.list {
        nested:Body_Value
        if depth<48 { nested=body_composite_type(b,l,field.type,depth+1) }
        if nested.node!=0 { rank=max(rank,nested.rank+1) }
        for name in field.names {
            label:=source_slice(file,name)
            if .Using in field.flags { label=cat("using ",label) }
            if .Subtype in field.flags { label=cat("#subtype ",label) }
            if field.tag.text!="" { label=cat(label," ",field.tag.text) }
            if nested.node!=0 { body_input(b,id,label,"typeid",nested) }
            else { body_default_input(b,id,label,"typeid",source_slice(file,field.type)) }
        }
    } }
    value:=body_output(b,id,"type","typeid",rank); body_place(b,l,id,rank); return value
}

body_struct_initializer :: proc(b:^Body_Projection,expr:^ast.Expr) -> ^ast.Struct_Type {
    inner:=ast.unparen_expr(expr); if inner==nil { return nil }
    #partial switch n in inner.derived {
    case ^ast.Struct_Type: return n
    case ^ast.Ident: if binding,ok:=body_binding(b,n.name); ok && binding.constant { return binding.struct_type }
    }
    return nil
}
