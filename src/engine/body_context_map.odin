package engine

import "base:runtime"
import "core:fmt"
import ast "core:odin/ast"
import "core:reflect"

body_context_value :: proc(b:^Body_Projection,l:^Body_Layout,expr:^ast.Implicit) -> Body_Value {
    id:=body_node(b,l.scope,.Context,"Context","runtime.Context",expr)
    value:=body_output(b,id,"context","runtime.Context",0)
    body_place(b,l,id,0); return value
}

body_selector_member :: proc(b:^Body_Projection,n:^ast.Selector_Expr,base_type:string) -> string {
    // The context keyword needs no import. Resolve its fields even when the
    // calling file imports the runtime under another name (or not at all).
    if base:=ast.unparen_expr(n.expr); base!=nil && base_type=="runtime.Context" {
        _,implicit:=base.derived.(^ast.Implicit)
        declared, _:=body_named_type(b,base_type)
        if implicit || declared==nil {
            field:=reflect.struct_field_by_name(runtime.Context,n.field.name)
            if field.type==nil { return "?" }
            Named :: ^runtime.Type_Info_Named when RTTI_POINTER_VARIANTS else runtime.Type_Info_Named
            if named,ok:=field.type.variant.(Named); ok && named.pkg!="" {
                return cat(named.pkg,".",named.name)
            }
            return fmt.aprintf("%v",field.type.id)
        }
    }
    return body_type_member(b,base_type,n.field.name)
}

