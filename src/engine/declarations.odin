package engine

import "core:strings"
import "core:mem"
import ast "core:odin/ast"
import parser "core:odin/parser"
import tokenizer "core:odin/tokenizer"

is_declaration_node :: proc(n:^Node) -> bool { return n!=nil && n.kind==.Declare }
is_variable_declaration :: proc(n:^Node) -> bool { return n!=nil && (n.kind==.Variable || n.kind==.Declare) }

// A declaration field keeps its raw draft. Socket types use the entered type
// without surrounding whitespace, so an incomplete edit cannot retain an old
// valid type behind the field.
declaration_value_type :: proc(n:^Node) -> string {
    if n==nil { return "?" }
    if n.kind==.Declare || n.kind==.Variable { return strings.trim_space(n.type_name) }
    return n.type_name
}

declaration_type_ast :: proc(expr:^ast.Expr,depth:=0) -> bool {
    if expr==nil || depth>64 { return false }
    if literal_type_ast(expr,depth) { return true }
    #partial switch n in expr.derived {
    case ^ast.Paren_Expr: return declaration_type_ast(n.expr,depth+1)
    case ^ast.Pointer_Type: return n.tag==nil && declaration_type_ast(n.elem,depth+1)
    case ^ast.Multi_Pointer_Type: return declaration_type_ast(n.elem,depth+1)
    case ^ast.Array_Type: return n.tag==nil && declaration_type_ast(n.elem,depth+1) && (n.len==nil || literal_value_ast(n.len,depth+1))
    case ^ast.Dynamic_Array_Type: return n.tag==nil && declaration_type_ast(n.elem,depth+1)
    case ^ast.Map_Type: return declaration_type_ast(n.key,depth+1) && declaration_type_ast(n.value,depth+1)
    case ^ast.Proc_Type,^ast.Struct_Type,^ast.Union_Type,^ast.Enum_Type,^ast.Bit_Field_Type,^ast.Bit_Set_Type,^ast.Matrix_Type,^ast.Fixed_Capacity_Dynamic_Array_Type,^ast.Typeid_Type: return true
    case ^ast.Call_Expr:
        // Parameterized named types, e.g. Pool(i32), are still one type.
        return literal_name_chain(n.expr)
    }; return false
}

declaration_type_text_error :: proc(value:string) -> string {
    text:=strings.trim_space(value)
    if text=="" || text=="?" { return "Enter an Odin variable type" }
    if len(text)>64*1024 { return "Variable type is too long" }
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    prefix:="package declaration_type\nvalue: "
    file:=ast.File{fullpath="declaration-type.odin",src=cat(prefix,text,"\n")}
    p:=parser.default_parser(); p.err=proc(pos:tokenizer.Pos,format:string,args:..any) {}; p.warn=p.err
    if !parser.parse_file(&p,&file) || len(file.decls)!=1 { return "Enter one valid Odin variable type" }
    decl,ok:=file.decls[0].derived.(^ast.Value_Decl)
    if !ok || len(decl.names)!=1 || len(decl.values)!=0 || len(decl.attributes)!=0 || !declaration_type_ast(decl.type) { return "Enter one valid Odin variable type" }
    end:=decl.type.end.offset-len(prefix)
    if end<0 || end>len(text) || strings.trim_space(text[end:])!="" { return "Enter one valid Odin variable type" }
    return ""
}

declaration_type_error :: proc(n:^Node) -> string {
    if !is_declaration_node(n) { return "Select a Declare node" }
    return declaration_type_text_error(n.type_name)
}

refresh_variable_links :: proc(g:^Graph) {
    for &link in g.links {
        link.broken=true
        link.broken=connection_error(g,link.from_node,link.from_socket,link.to_node,link.to_socket)!=""
    }
}

sync_variable_reference_type :: proc(g:^Graph,n:^Node,binding:^Node) {
    if n==nil || binding==nil || (n.kind!=.Read && n.kind!=.Assign) { return }
    if is_variable_declaration(binding) || binding.kind==.Range { n.type_name=strings.clone(declaration_value_type(binding)) }
    else if binding.kind==.Entry { for parameter in g.params { if parameter.name==n.name { n.type_name=strings.clone(parameter.type_name); break } } }
    if n.kind==.Read { sync_read_output(g,n) }
    else {
        for &input in n.inputs { if input.kind==.Value { input.type_name=strings.clone(n.type_name) } }
        for &output in n.outputs { if output.kind==.Value { output.type_name=strings.clone(n.type_name) } }
    }
}

record_declaration_type :: proc(g:^Graph,node_id:Id,value:string) -> string {
    if g==nil { return "Open an authored graph" }
    if g.read_only { return "Source graphs are read-only" }
    n:=node_by_id(g,node_id); if !is_declaration_node(n) { return "Select a Declare node" }
    state:=variable_name_usage(g)
    defer { delete(state.bindings); delete(state.references); delete(state.ambiguous); delete(state.ambiguous_scope); delete(state.expression_active); delete(state.available); delete(state.executed); delete(state.done) }
    // Collect binding identities before the edit; names alone can cross shadows.
    references:[dynamic]Id; defer delete(references)
    for &reference in g.nodes {
        if reference.kind!=.Read && reference.kind!=.Assign { continue }
        if variable_reference_binding(&state,&reference)==node_id { append(&references,reference.id) }
    }
    n.type_name=strings.clone(value)
    for &output in n.outputs { if output.kind==.Value { output.type_name=strings.clone(declaration_value_type(n)) } }
    for id in references { reference:=node_by_id(g,id); reference.callee_id=node_id; sync_variable_reference_type(g,reference,n) }
    refresh_variable_links(g)
    return declaration_type_error(n)
}
