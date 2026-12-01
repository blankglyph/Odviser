package engine

import ast "core:odin/ast"
import "core:strings"

body_slice_type :: proc(b:^Body_Projection,text:string,has_high:bool) -> string {
    text:=strings.trim_space(text)
    if text=="" || text=="?" { return "?" }
    if text=="string" || text=="string16" || strings.has_prefix(text,"[]") { return text }
    // Socket types are source spellings. Parse the type so nested brackets
    // in array bounds and element types retain their original meaning.
    file,err:=parse_source_file("slice-type.odin",cat("package slice_type\nvalue: ",text,"\n"))
    if err!="" || len(file.decls)!=1 { return "?" }
    decl,ok:=file.decls[0].derived.(^ast.Value_Decl); if !ok { return "?" }
    result,_:=body_slice_result(b,file,decl.type,has_high,true,0)
    return result
}

body_slice_result :: proc(b:^Body_Projection,file:^ast.File,expr:^ast.Expr,has_high,allow_pointer:bool,depth:int) -> (result:string,keeps_type:bool) {
    if expr==nil || depth>24 { return "?",false }
    element,tag:^ast.Expr
    #partial switch n in expr.derived {
    case ^ast.Ident,^ast.Selector_Expr:
        text:=source_slice(file,expr)
        if text=="string" || text=="string16" { return text,true }
        entry,alias:=body_named_type(b,text); if entry==nil { return "?",false }
        resolver:=b^; resolver.entry=entry; resolver.frame= -1
        inner,keep:=body_slice_result(&resolver,entry.file,entry.value,has_high,allow_pointer,depth+1)
        if keep { return text,true }
        if alias!="" && inner!="?" {
            params:=qualified_parameters(b.catalog,entry,alias,[]Parameter{{type_name=inner}})
            inner=params[0].type_name; delete(params)
        }
        return inner,false
    case ^ast.Distinct_Type: return body_slice_result(b,file,n.type,has_high,allow_pointer,depth+1)
    case ^ast.Helper_Type: return body_slice_result(b,file,n.type,has_high,allow_pointer,depth+1)
    case ^ast.Paren_Expr: return body_slice_result(b,file,n.expr,has_high,allow_pointer,depth+1)
    case ^ast.Pointer_Type:
        if !allow_pointer || n.tag!=nil { return "?",false }
        inner,_:=body_slice_result(b,file,n.elem,has_high,false,depth+1); return inner,false
    case ^ast.Multi_Pointer_Type:
        if !has_high { return source_slice(file,expr),true }; element=n.elem
    case ^ast.Array_Type:
        if n.len==nil && n.tag==nil { return source_slice(file,expr),true }; element=n.elem; tag=n.tag
    case ^ast.Dynamic_Array_Type: element=n.elem; tag=n.tag
    case ^ast.Fixed_Capacity_Dynamic_Array_Type: element=n.elem; tag=n.tag
    }
    if element==nil { return "?",false }
    if tag!=nil {
        directive,ok:=tag.derived.(^ast.Basic_Directive)
        if !ok || directive.name!="soa" { return "?",false }
        return cat("#soa[]",source_slice(file,element)),false
    }
    return cat("[]",source_slice(file,element)),false
}

body_slice :: proc(b:^Body_Projection,l:^Body_Layout,n:^ast.Slice_Expr,depth:int) -> Body_Value {
    values:[3]Body_Value
    labels:=[3]string{"collection","low (0)","high (omitted)"}
    rank:=0
    operands:=[3]^ast.Expr{n.expr,n.low,n.high}
    for expr,i in operands {
        values[i].type_name="?"
        if expr==nil { continue }
        if i==1 { labels[i]="low" }; if i==2 { labels[i]="high (exclusive)" }
        projected:=body_expression(b,l,expr,"?",depth)
        if len(projected)>0 { values[i]=projected[0]; rank=max(rank,values[i].rank+1) }
        delete(projected)
    }
    t:=body_slice_type(b,values[0].type_name,n.high!=nil)
    id:=body_node(b,l.scope,.Slice,"Slice",t,n)
    for value,i in values {
        pin_type:=value.type_name; if i>0 && value.node==0 { pin_type="int" }
        body_input(b,id,labels[i],pin_type,value)
    }
    output:=body_output(b,id,"value",t,rank); body_place(b,l,id,rank)
    return output
}
