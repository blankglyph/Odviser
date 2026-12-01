package engine

import ast "core:odin/ast"
import "core:strings"

@(private="file")
Collection_Type_Operand :: struct { label,type_name:string, expr:^ast.Expr }

body_map_index_types :: proc(b:^Body_Projection,text:string,depth:=0) -> (key,element:string,ok:bool) {
    if key,element,ok=body_map_types(text); ok { return }
    if depth>=12 || text=="" || text=="?" || strings.has_prefix(text,"[") || body_scalar_type(text) { return }
    resolver:=b^; var_expr:^ast.Expr; alias:=""
    if binding,local:=body_binding(b,text); local {
        if !binding.constant { return }
        var_expr=binding.constant_expr; resolver.frame=binding.frame
    } else {
        entry,prefix:=body_named_type(b,text); if entry==nil { return }
        resolver.entry=entry; resolver.frame= -1; var_expr=entry.value; alias=prefix
    }
    if var_expr==nil { return }
    if distinct_type,found:=var_expr.derived.(^ast.Distinct_Type); found { var_expr=distinct_type.type }
    #partial switch _ in var_expr.derived {
    case ^ast.Map_Type,^ast.Ident,^ast.Selector_Expr:
        key,element,ok=body_map_index_types(&resolver,source_slice(resolver.entry.file,var_expr),depth+1)
    }
    if ok && alias!="" {
        pins:=qualified_parameters(b.catalog,resolver.entry,alias,[]Parameter{{type_name=key},{type_name=element}})
        key,element=pins[0].type_name,pins[1].type_name; delete(pins)
    }
    return
}

// Type operands can themselves be collections. Dimensions are compile-time
// expressions and retain their spelling without entering the execution chain.
body_composite_type :: proc(b:^Body_Projection,l:^Body_Layout,expr:^ast.Expr,depth:=0) -> Body_Value {
    inner:=ast.unparen_expr(expr); if inner==nil { return {} }
    parts:[2]Collection_Type_Operand
    kind:Node_Kind; title:string; tag:^ast.Expr
    #partial switch n in inner.derived {
    case ^ast.Struct_Type: return body_struct_type(b,l,n,depth)
    case ^ast.Map_Type:
        kind=.MapType; title="Map Type"
        parts={ {"key type","typeid",n.key}, {"value type","typeid",n.value} }
    case ^ast.Array_Type:
        tag=n.tag; parts[1]={"element type","typeid",n.elem}
        if n.len==nil { kind=.SliceType; title="Slice Type" }
        else {
            kind=.ArrayType; title="Array Type"
            parts[0]={"length / index",body_known_type(b,n.len),n.len}
        }
    case ^ast.Dynamic_Array_Type:
        kind=.DynamicArrayType; title="Dynamic Array Type"; tag=n.tag
        parts[1]={"element type","typeid",n.elem}
    case ^ast.Fixed_Capacity_Dynamic_Array_Type:
        kind=.DynamicArrayType; title="Fixed-Capacity Dynamic Array Type"; tag=n.tag
        parts={ {"capacity","int",n.capacity}, {"element type","typeid",n.elem} }
    case: return {}
    }
    if tag!=nil { title=cat(source_slice(b.entry.file,tag)," ",title) }
    nested:[2]Body_Value; rank:=0
    for part,i in parts {
        if part.expr!=nil && part.type_name=="typeid" && depth<48 {
            nested[i]=body_composite_type(b,l,part.expr,depth+1)
            if nested[i].node!=0 { rank=max(rank,nested[i].rank+1) }
        }
    }
    id:=body_node(b,l.scope,kind,title,source_slice(b.entry.file,inner),inner)
    for part,i in parts {
        if part.expr==nil { continue }
        body_input(b,id,part.label,part.type_name,nested[i])
        if nested[i].node==0 {
            node:=node_by_id(b.graph,id); socket:=&node.inputs[len(node.inputs)-1]
            socket.has_default=true; socket.default_value=source_slice(b.entry.file,part.expr)
        }
    }
    value:=body_output(b,id,"type","typeid",rank); body_place(b,l,id,rank); return value
}

body_make_collection_type :: proc(b:^Body_Projection,call:^ast.Call_Expr) -> string {
    if name_of(call.expr)!="make" || len(call.args)==0 { return "" }
    expr:=ast.unparen_expr(call.args[0]); if expr==nil { return "" }
    #partial switch n in expr.derived {
    case ^ast.Array_Type: if n.len!=nil { return "" }
    case ^ast.Dynamic_Array_Type,^ast.Map_Type:
    case: return ""
    }
    if _,local:=body_binding(b,"make"); local || body_symbol(b,call.expr)!=nil { return "" }
    return source_slice(b.entry.file,expr)
}
