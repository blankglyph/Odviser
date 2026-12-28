package engine

import "core:fmt"
import "core:strings"
import ast "core:odin/ast"

// Source-body graphs describe syntax and value flow. They are never fed back to
// the generator. Unknown/ambiguous types remain '?' rather than being guessed.
Body_Value :: struct { node, socket:Id, type_name:string, rank:int }
Body_Binding :: struct { name,type_name:string, declaration:Id, frame:int, addressable,constant:bool, proc_type:^ast.Proc_Type, struct_type:^ast.Struct_Type, constant_expr:^ast.Expr }
Body_Frame :: struct { parent:int, scope:Id, procedure_boundary:bool }
Body_Cursor :: struct { previous:Id, y:f32 }
Body_Layout :: struct { scope:Id, base_y,max_y:f32, rows:map[int]f32 }
Body_Control_Target :: struct { parent:^Body_Control_Target, node:Id, label:string, is_loop,is_switch:bool, post:^ast.Stmt, next_case:Id }
Body_Projection :: struct {
    project:^Project,
    graph:^Graph,
    catalog:^Catalog,
    entry:^Catalog_Entry,
    bindings:[dynamic]Body_Binding,
    frames:[dynamic]Body_Frame,
    frame:int,
    cursors:map[Id]Body_Cursor,
    target:^Body_Control_Target,
    block:^ast.Stmt,
    last_defer:Id,
    results:[]Parameter,
    literal_bodies:[dynamic]Body_Literal_Body,
    forward_reads:[dynamic]Body_Forward_Read,
    loops:[dynamic]Body_Loop,
    structures:map[string]^ast.Struct_Type,
}

body_projection :: proc(entry:^Catalog_Entry,catalog:^Catalog=nil) -> Graph {
    if entry==nil { return {} }
    if catalog!=nil && catalog.syntax_store!=nil && !ensure_entry_syntax(catalog,entry) { return {} }
    p:=new_project(); id:=create_graph(&p,entry.name,entry.package_path,entry.package_name); g:=graph_by_id(&p,id)
    for param in entry.params { item:=param; item.id=new_id(&p); append(&g.params,item) }
    for result in entry.results { item:=result; item.id=new_id(&p); append(&g.results,item) }
    root:=scope_by_id(g,g.root_scope).entry; input:=node_by_id(g,root)
    input.name=cat(entry.name," inputs"); input.source=entry.source
    sync_sockets(&p,&input.outputs,g.params[:])
    b:=Body_Projection{project=&p,graph=g,catalog=catalog,entry=entry,cursors=make(map[Id]Body_Cursor),results=g.results[:]}
    defer delete(b.cursors); defer delete(b.frames); defer delete(b.bindings)
    defer delete(b.literal_bodies); defer delete(b.forward_reads)
    defer delete(b.loops)
    b.structures=make(map[string]^ast.Struct_Type); defer delete(b.structures)
    append(&b.frames,Body_Frame{parent= -1,scope=g.root_scope})
    b.cursors[g.root_scope]=Body_Cursor{previous=root}
    for param in g.params { append(&b.bindings,Body_Binding{name=param.name,type_name=param.type_name,declaration=root,frame=0}) }
    body_bind_generic_names(&b,entry.value)
    // Named results are locals as well as Return inputs.
    for result in g.results { if !body_unnamed_result(result.name) { append(&b.bindings,Body_Binding{name=result.name,type_name=result.type_name,declaration=root,frame=0,addressable=true}) } }
    body_statement(&b,entry.body,g.root_scope)
    body_finish_procedure_literals(&b)
    body_finish_loops(&b)
    g.read_only=true
    layout_graph_left_to_right(g)
    if project_near_parameter_inputs(g) { layout_graph_left_to_right(g) }
    return g^
}

body_unnamed_result :: proc(name:string) -> bool {
    if !strings.has_prefix(name,"result") || len(name)<=len("result") { return false }
    for c in name[len("result"):] { if c<'0' || c>'9' { return false } }; return true
}

body_binding :: proc(b:^Body_Projection,name:string) -> (Body_Binding,bool) {
    frame:=b.frame; constants_only:=false
    for frame>=0 {
        for i:=len(b.bindings)-1;i>=0;i-=1 {
            binding:=b.bindings[i]
            if binding.frame==frame && binding.name==name && (!constants_only || binding.constant) { return binding,true }
        }
        constants_only=constants_only || b.frames[frame].procedure_boundary
        frame=b.frames[frame].parent
    }; return {},false
}
body_child_frame :: proc(b:^Body_Projection,scope:Id) -> int {
    previous:=b.frame; append(&b.frames,Body_Frame{parent=previous,scope=scope}); b.frame=len(b.frames)-1; return previous
}
body_scope_init :: proc(b:^Body_Projection,scope:Id) {
    if _,exists:=b.cursors[scope]; exists { return }
    if s:=scope_by_id(b.graph,scope); s!=nil { b.cursors[scope]=Body_Cursor{previous=s.entry} }
}
body_layout :: proc(b:^Body_Projection,scope:Id) -> Body_Layout {
    body_scope_init(b,scope); cursor:=b.cursors[scope]
    return Body_Layout{scope=scope,base_y=cursor.y,max_y=cursor.y,rows=make(map[int]f32)}
}
body_place :: proc(b:^Body_Projection,l:^Body_Layout,id:Id,rank:int) {
    n:=node_by_id(b.graph,id); if n==nil { return }
    y:=l.rows[rank]; height:=max(f32(145),f32(max(len(n.inputs),len(n.outputs)))*24+82)
    n.position={f32(rank)*440,l.base_y+y}; l.rows[rank]=y+height+36; l.max_y=max(l.max_y,l.base_y+y+height+36)
}
body_exec :: proc(b:^Body_Projection,scope:Id,id:Id) {
    body_scope_init(b,scope); cursor:=b.cursors[scope]
    if cursor.previous!=0 { _=connect_exec(b.project,b.graph,cursor.previous,id) }
    cursor.previous=id
    if n:=node_by_id(b.graph,id); n!=nil && terminal_execution(n.kind) { cursor.previous=0 }; b.cursors[scope]=cursor
}
body_link :: proc(b:^Body_Projection,value:Body_Value,node,socket:Id) {
    if value.node==0 || value.socket==0 || socket==0 { return }
    // AST source graphs can contain untyped literals, generic parameters, and
    // compiler conversions; use the compiler's syntax edge without pretending
    // that the authoring validator has performed full Odin type checking.
    append(&b.graph.links,Link{id=new_id(b.project),from_node=value.node,from_socket=value.socket,to_node=node,to_socket=socket})
}
body_input :: proc(b:^Body_Projection,id:Id,name,type_name:string,value:Body_Value) {
    n:=node_by_id(b.graph,id); socket:=add_socket(b.project,&n.inputs,name,type_name); body_link(b,value,id,socket)
}
body_output :: proc(b:^Body_Projection,id:Id,name,type_name:string,rank:int) -> Body_Value {
    type_name:=type_name
    if type_name=="" { type_name="?" }
    socket:=add_socket(b.project,&node_by_id(b.graph,id).outputs,name,type_name)
    return Body_Value{node=id,socket=socket,type_name=type_name,rank=rank}
}
body_node :: proc(b:^Body_Projection,scope:Id,kind:Node_Kind,name,type_name:string,source:^ast.Node) -> Id {
    id:=create_node(b.project,b.graph,kind,scope,{},type_name); n:=node_by_id(b.graph,id)
    n.name=strings.clone(name); n.value=source_slice(b.entry.file,source); n.source=location(source)
    // Branch sockets and arm routes are standardized in both authored and
    // source graphs; expressions bind to those existing bool sockets.
    if kind==.Branch { return id }
    // Projection builds its own sockets from the AST, not create_node defaults.
    clear(&n.inputs); clear(&n.outputs)
    return id
}
body_execution_sockets :: proc(b:^Body_Projection,id:Id,terminal:=false) {
    n:=node_by_id(b.graph,id); add_socket(b.project,&n.inputs,"exec","",.Execution)
    if !terminal { add_socket(b.project,&n.outputs,"then","",.Execution) }
}
body_scalar_type :: proc(name:string) -> bool {
    for t in ([]string{"i8","i16","i32","i64","i128","int","u8","u16","u32","u64","u128","uint","uintptr","f16","f32","f64","bool","string","cstring","rune","byte","rawptr","typeid","any"}) { if name==t { return true } }; return false
}

// Resolve import aliases in the declaring file, including configured collection
// paths already resolved by the catalog. A local with the same name shadows it.
body_import_package :: proc(b:^Body_Projection,alias:string) -> string {
    if b.catalog==nil || b.entry.file==nil { return "" }
    if _,local:=body_binding(b,alias); local { return "" }
    if b.catalog.navigation.active!=nil { return b.catalog.navigation.body_imports[{b.entry.file,alias}] }
    for imp in b.catalog.entries {
        if imp.kind!=.Import || imp.name!=alias || imp.file!=b.entry.file { continue }
        for rel in b.catalog.relations {
            if rel.kind==.Import && rel.source.file==imp.source.file && rel.source.offset==imp.source.offset && strings.has_suffix(rel.to_key,"::package") {
                return rel.to_key[:len(rel.to_key)-len("::package")]
            }
        }
    }; return ""
}
body_symbol :: proc(b:^Body_Projection,expr:^ast.Expr) -> ^Catalog_Entry {
    if b.catalog==nil || expr==nil { return nil }
    if paren,ok:=expr.derived.(^ast.Paren_Expr); ok { return body_symbol(b,paren.expr) }
    key:=""; name:=name_of(expr)
    if name!="" { if _,local:=body_binding(b,name); local { return nil }; key=cat(b.entry.package_path,"::",name) }
    else if selector,ok:=expr.derived.(^ast.Selector_Expr); ok {
        path:=body_import_package(b,name_of(selector.expr)); if path!="" { key=cat(path,"::",selector.field.name) }
    }
    if key=="" { return nil }
    return body_lookup_entry(b.catalog,key)
}
body_lookup_entry :: proc(c:^Catalog,key:string) -> ^Catalog_Entry {
    entry:=unique_active_catalog_entry(c,key)
    if c.syntax_store!=nil && !ensure_entry_syntax(c,entry) { return nil }
    return entry
}
body_call_target :: proc(b:^Body_Projection,call:^ast.Call_Expr) -> ^Catalog_Entry {
    if name:=name_of(ast.unparen_expr(call.expr)); name!="" { if _,local:=body_binding(b,name); local { return nil } }
    target:=body_symbol(b,call.expr)
    if target==nil && b.catalog!=nil {
        if b.catalog.navigation.active!=nil {
            if key,ok:=b.catalog.navigation.calls[{b.entry.key,call.pos.file,call.pos.offset}]; ok { target=body_lookup_entry(b.catalog,key) }
        } else { for rel in b.catalog.relations {
            if rel.kind==.Call && rel.from_key==b.entry.key && rel.source.offset==call.pos.offset && rel.source.file==call.pos.file && !rel.unresolved && !rel.conditional {
                target=body_lookup_entry(b.catalog,rel.to_key); break
            }
        } }
    }
    if target==nil { return nil }
    // Imported libraries frequently export a constant alias to a procedure.
    // Resolve that alias in its own declaring package/file, not the caller's.
    for hop:=0;hop<8 && target.kind==.Constant && target.value!=nil;hop+=1 {
        resolver:=b^; resolver.entry=target; resolver.bindings=nil
        next:=body_symbol(&resolver,target.value); if next==nil || next==target { return nil }; target=next
    }
    if target.kind==.Procedure || target.kind==.Foreign || target.kind==.Type { return target }
    // A proc group is only resolved when arity and known argument types select a
    // single concrete alternative. Ambiguous/polymorphic overloads stay unknown.
    if target.kind==.Overload && target.value!=nil {
        if group,ok:=target.value.derived.(^ast.Proc_Group); ok {
            selected:^Catalog_Entry; matches:=0
            for expr in group.args {
                resolver:=b^; resolver.entry=target; resolver.bindings=nil
                candidate:=body_symbol(&resolver,expr); if candidate==nil || candidate.kind!=.Procedure || len(candidate.params)!=len(call.args) { continue }
                match:=true
                for arg,i in call.args { t:=body_known_type(b,arg); expected:=candidate.params[i].type_name
                    if t!="?" && t!="" && expected!="?" && !strings.contains(expected,"$") && t!=expected { match=false; break }
                }
                if match { selected=candidate; matches+=1 }
            }
            if matches==1 { return selected }
        }
    }; return nil
}
body_named_type :: proc(b:^Body_Projection,name:string) -> (entry:^Catalog_Entry,alias:string) {
    if b.catalog==nil { return }
    name:=name; path:=b.entry.package_path
    if dot:=strings.index(name,"."); dot>=0 {
        alias=name[:dot]; path=body_import_package(b,alias); name=name[dot+1:]
    }
    if path!="" && name!="" && name!="?" { entry=body_lookup_entry(b.catalog,cat(path,"::",name)) }
    if entry!=nil && entry.kind!=.Type { entry=nil }
    return
}
body_type_member :: proc(b:^Body_Projection,type_name,field:string,depth:=0) -> string {
    if depth>16 { return "?" }
    text:=strings.trim(type_name," "); for strings.has_prefix(text,"^") { text=text[1:] }
    local:=b.structures[text]
    if binding,found:=body_binding(b,text); found { local=binding.struct_type; if local==nil { return "?" } }
    if local!=nil {
        if local.fields==nil { return "?" }
        for item in local.fields.list { for ident in item.names {
            if name_of(ident)==field { return source_slice(b.entry.file,item.type) }
        } }
        promoted:="?"
        for item in local.fields.list { if .Using in item.flags {
            member:=body_type_member(b,source_slice(b.entry.file,item.type),field,depth+1)
            if member=="?" { continue }; if promoted!="?" { return "?" }; promoted=member
        } }
        return promoted
    }
    target,alias:=body_named_type(b,text); if target==nil || target.value==nil { return "?" }
    if structure,ok:=target.value.derived.(^ast.Struct_Type); ok && structure.fields!=nil {
        for f in structure.fields.list { for ident in f.names { if name_of(ident)==field {
            t:=source_slice(target.file,f.type); if t=="" { return "?" }
            params:=qualified_parameters(b.catalog,target,alias,[]Parameter{{name=field,type_name=t}})
            result:=params[0].type_name; delete(params); return result
        } } }
    }; return "?"
}
body_element_type :: proc(type_name:string) -> string {
    text:=strings.trim(type_name," "); if strings.has_prefix(text,"[]") { return text[2:] }
    if strings.has_prefix(text,"[dynamic]") { return text[len("[dynamic]"):] }
    if strings.has_prefix(text,"[") { close:=strings.index(text,"]"); if close>=0 { return text[close+1:] } }
    if text=="string" { return "rune" }; return "?"
}
body_map_types :: proc(type_name:string) -> (key,value:string,known:bool) {
    text:=strings.trim(type_name," "); if !strings.has_prefix(text,"map") { return "?","?",false }
    text=strings.trim(text[3:]," "); if len(text)==0 || text[0]!='[' { return "?","?",false }
    depth:=0
    for c,i in text {
        if c=='[' { depth+=1 }; if c==']' { depth-=1; if depth==0 {
            key=strings.trim(text[1:i]," "); value=strings.trim(text[i+1:]," ")
            if key!="" && value!="" { return key,value,true }; return "?","?",false
        } }
    }; return "?","?",false
}
body_implicit_selector :: proc(expr:^ast.Expr) -> bool {
    value:=ast.unparen_expr(expr); if value==nil { return false }
    _,implicit:=value.derived.(^ast.Implicit_Selector_Expr); return implicit
}
// Infer the contextual member from the container in ".X in set" or "m[.X]".
// A fixed array bound may be a constant, so only an indexed enum supplies a type.
body_selector_key_type :: proc(b:^Body_Projection,type_name:string,bit_set_only:=false) -> string {
    text:=strings.trim_space(type_name)
    entry,alias:=body_named_type(b,text)
    if entry!=nil && entry.value!=nil { text=source_slice(entry.file,entry.value) }
    if bit_set_only && !strings.has_prefix(text,"bit_set[") { return "?" }
    key:="?"
    if map_key,_,ok:=body_map_types(text); ok { key=map_key }
    else if strings.has_prefix(text,"bit_set[") {
        if end:=strings.index_any(text,";]"); end>len("bit_set[") {
            elem:=strings.trim_space(text[len("bit_set["):end]); if !strings.contains(elem,"..") { key=elem }
        }
    } else if strings.has_prefix(text,"[") {
        if end:=strings.index(text,"]"); end>1 {
            bound:=strings.trim_space(text[1:end]); resolver:=b^; if entry!=nil { resolver.entry=entry }
            enum_entry,_:=body_named_type(&resolver,bound)
            if enum_entry!=nil && enum_entry.value!=nil {
                if _,ok:=enum_entry.value.derived.(^ast.Enum_Type); ok { key=bound }
            }
        }
    }
    if key!="?" && alias!="" && entry!=nil {
        params:=qualified_parameters(b.catalog,entry,alias,[]Parameter{{type_name=key}})
        key=params[0].type_name; delete(params)
    }
    return key
}
body_index_type :: proc(type_name:string) -> string {
    text:=strings.trim(type_name," "); if text=="string" { return "u8" }
    if _,value,known:=body_map_types(text); known { return value }; return body_element_type(text)
}
body_iteration_types :: proc(type_name:string) -> (first,second:string) {
    if key,value,known:=body_map_types(type_name); known { return key,value }
    first=body_element_type(type_name); if first!="?" { return first,"int" }; return "?","?"
}
body_known_type :: proc(b:^Body_Projection,expr:^ast.Expr,depth:=0) -> string {
    if expr==nil || depth>24 { return "?" }
    #partial switch n in expr.derived {
    case ^ast.Paren_Expr: return body_known_type(b,n.expr,depth+1)
    case ^ast.Field_Value: return body_known_type(b,n.value,depth+1)
    case ^ast.Implicit: return "runtime.Context"
    case ^ast.Array_Type,^ast.Dynamic_Array_Type,^ast.Fixed_Capacity_Dynamic_Array_Type,^ast.Map_Type,^ast.Struct_Type: return "typeid"
    case ^ast.Proc_Lit: return source_slice(b.entry.file,n.type)
    case ^ast.Type_Assertion: return body_asserted_type(b,n,body_known_type(b,n.expr,depth+1),"?")
    case ^ast.Ternary_If_Expr: return body_ternary_type(b,n,"?",depth+1)
    case ^ast.Ident:
        if binding,ok:=body_binding(b,n.name); ok { return binding.type_name }
        if n.name=="true" || n.name=="false" { return "bool" }
        if target:=body_symbol(b,expr); target!=nil {
            t:=source_slice(target.file,target.declared_type); if t!="" { return t }
            if target.value!=nil && target.value!=expr { if literal,ok:=target.value.derived.(^ast.Basic_Lit); ok { return body_literal_type(literal.tok.text,"?") } }
        } else {
            if n.name=="ODIN_OS" { return "runtime.Odin_OS_Type" }
            if n.name=="ODIN_ARCH" { return "runtime.Odin_Arch_Type" }
        }
    case ^ast.Basic_Lit: return body_literal_type(n.tok.text,"?")
    case ^ast.Comp_Lit: t:=source_slice(b.entry.file,n.type); if t!="" { return t }
    case ^ast.Type_Cast: return source_slice(b.entry.file,n.type)
    case ^ast.Selector_Expr: return body_selector_member(b,n,body_known_type(b,n.expr,depth+1))
    case ^ast.Index_Expr:
        collection:=body_known_type(b,n.expr,depth+1)
        if _,item,ok:=body_map_index_types(b,collection); ok { return item }
        return body_index_type(collection)
    case ^ast.Slice_Expr: return body_slice_type(b,body_known_type(b,n.expr,depth+1),n.high!=nil)
    case ^ast.Unary_Expr:
        t:=body_known_type(b,n.expr,depth+1); if n.op.text=="&" && t!="?" { return cat("^",t) }; if n.op.text=="!" { return "bool" }; return t
    case ^ast.Deref_Expr: t:=body_known_type(b,n.expr,depth+1); if strings.has_prefix(t,"^") { return t[1:] }
    case ^ast.Call_Expr:
        if callee:=ast.unparen_expr(n.expr); callee!=nil {
            #partial switch _ in callee.derived {
            case ^ast.Array_Type,^ast.Dynamic_Array_Type,^ast.Fixed_Capacity_Dynamic_Array_Type,^ast.Map_Type,^ast.Struct_Type: return source_slice(b.entry.file,callee)
            }
        }
        if t:=body_make_collection_type(b,n); t!="" { return t }
        if signature:=body_callable_signature(b,n.expr); signature!=nil {
            if signature.results!=nil && len(signature.results.list)>0 { return source_slice(b.entry.file,signature.results.list[0].type) }
            return "?"
        }
        target:=body_call_target(b,n); if target!=nil { if target.kind==.Type { return source_slice(b.entry.file,n.expr) }; if len(target.results)>0 { return target.results[0].type_name } }
        if body_scalar_type(name_of(n.expr)) { return name_of(n.expr) }
        if name_of(n.expr)=="len" || name_of(n.expr)=="cap" || name_of(n.expr)=="size_of" { return "int" }
        if key:=body_builtin_operator(b,n.expr,target); key!="" { if key=="length" { return "int" }; return body_numeric_argument_type(b,n.args,"?",depth+1) }
    case ^ast.Or_Else_Expr:
        t:=body_known_type(b,n.x,depth+1)
        if t=="?" { t=body_known_type(b,n.y,depth+1) }
        return t
    case ^ast.Binary_Expr:
        op:=n.op.text; if body_boolean_binary(op) { return "bool" }
        left:=body_known_type(b,n.left,depth+1); if op=="<<" || op==">>" { return left }
        right:=body_known_type(b,n.right,depth+1); untyped_left,untyped_right:=body_untyped_numeric(n.left),body_untyped_numeric(n.right)
        if untyped_left && !untyped_right && operator_type_mask(right)&OP_NUMERIC!=0 { return right }
        if untyped_left && untyped_right && (left=="f64" || right=="f64") { return "f64" }; return left
    }; return "?"
}
body_literal_type :: proc(text,expected:string) -> string {
    if len(text)>0 && (text[0]=='"' || text[0]=='`') { return "string" }
    if len(text)>0 && text[0]=='\'' { return "rune" }
    if text=="true" || text=="false" { return "bool" }
    if expected!="" && expected!="?" { return expected }
    prefixed_integer:=false; for prefix in ([]string{"0b","0o","0d","0z","0x"}) { if strings.has_prefix(text,prefix) { prefixed_integer=true } }
    if !prefixed_integer && strings.contains_any(text,".eE") { return "f64" }; return "int"
}

// Only an untyped literal expression adopts its surrounding numeric type.
// Identifier/cast/procedure values retain their declared types, including when
// two genuinely typed operands are incompatible.
body_untyped_numeric :: proc(expr:^ast.Expr,depth:=0) -> bool {
    if expr==nil || depth>48 { return false }
    #partial switch n in expr.derived {
    case ^ast.Basic_Lit:
        text:=n.tok.text; return len(text)>0 && text[0]>='0' && text[0]<='9'
    case ^ast.Paren_Expr: return body_untyped_numeric(n.expr,depth+1)
    case ^ast.Unary_Expr: return (n.op.text=="+" || n.op.text=="-" || n.op.text=="~") && body_untyped_numeric(n.expr,depth+1)
    case ^ast.Binary_Expr:
        key:=body_operator_key(n.op.text); if key=="" || key=="equal" || key=="not_equal" || key=="less" || key=="less_equal" || key=="greater" || key=="greater_equal" || key=="and" || key=="or" { return false }
        return body_untyped_numeric(n.left,depth+1) && body_untyped_numeric(n.right,depth+1)
    }; return false
}

body_numeric_argument_type :: proc(b:^Body_Projection,args:[]^ast.Expr,expected:string,depth:=0) -> string {
    if depth>24 { return "?" }
    inferred:="?"
    for arg in args {
        value:=arg; if field,ok:=arg.derived.(^ast.Field_Value); ok { value=field.value }
        t:=body_known_type(b,value,depth+1)
        if operator_type_mask(t)&OP_NUMERIC==0 { continue }
        if !body_untyped_numeric(value) { return t }
        if inferred=="?" || t=="f64" { inferred=t }
    }
    if operator_type_mask(expected)&OP_NUMERIC!=0 { return expected }; return inferred
}

body_source_value :: proc(b:^Body_Projection,l:^Body_Layout,expr:^ast.Expr,expected,label:string) -> Body_Value {
    // These operands have no side effects, even on the lazy side of or_else.
    if inner:=ast.unparen_expr(expr); inner!=nil {
        #partial switch n in inner.derived {
        case ^ast.Undef: return body_uninitialized_value(b,l,n,expected)
        case ^ast.Implicit_Selector_Expr: return body_selector_value(b,l,n,expected)
        case ^ast.Implicit: return body_context_value(b,l,n)
        case ^ast.Array_Type,^ast.Dynamic_Array_Type,^ast.Fixed_Capacity_Dynamic_Array_Type,^ast.Map_Type,^ast.Struct_Type: return body_composite_type(b,l,inner)
        case ^ast.Proc_Lit: return body_procedure_literal(b,l,n)
        }
    }
    t:=body_known_type(b,expr); if t=="" { t="?" }
    // A literal needs no lazy evaluation boundary. Keep the old Source-node
    // allocation shape so changing its card does not renumber later nodes.
    id:=body_node(b,l.scope,.Source,label,t,expr)
    if token,ok:=body_string_literal(expr); ok {
        if value,err:=string_literal_value(token); err=="" {
            node:=node_by_id(b.graph,id); node.kind=.Literal; node.name="String"; node.type_name="string"; node.value=value; t="string"
        }
    }
    result:=body_output(b,id,"value",t,0); body_place(b,l,id,0); return result
}

body_uninitialized_value :: proc(b:^Body_Projection,l:^Body_Layout,expr:^ast.Undef,expected:string) -> Body_Value {
    t:=expected if expected!="" else "?"
    id:=body_node(b,l.scope,.Uninitialized,"Uninitialized",t,expr)
    value:=body_output(b,id,"value",t,0); body_place(b,l,id,0); return value
}

body_selector_value :: proc(b:^Body_Projection,l:^Body_Layout,selector:^ast.Implicit_Selector_Expr,expected:string) -> Body_Value {
    t:=expected if expected!="" else "?"
    id:=body_node(b,l.scope,.ImplicitSelector,cat(".",selector.field.name),t,selector)
    value:=body_output(b,id,"value",t,0); body_place(b,l,id,0); return value
}

body_string_literal :: proc(expr:^ast.Expr,depth:=0) -> (text:string,ok:bool) {
    if expr==nil || depth>48 { return "",false }
    #partial switch n in expr.derived {
    case ^ast.Paren_Expr: return body_string_literal(n.expr,depth+1)
    case ^ast.Basic_Lit: if body_literal_type(n.tok.text,"?")=="string" { return n.tok.text,true }
    }; return "",false
}

body_operator_key :: proc(token:string,unary:=false) -> string {
    if unary {
        switch token { case "+":return "positive"; case "-":return "negate"; case "~":return "bit_not"; case "!":return "not" }
        return ""
    }
    switch token {
    case "+":return "add"; case "-":return "subtract"; case "*":return "multiply"; case "/":return "divide"
    case "%":return "remainder"; case "%%":return "modulo"
    case "==":return "equal"; case "!=":return "not_equal"; case "<":return "less"; case "<=":return "less_equal"; case ">":return "greater"; case ">=":return "greater_equal"
    case "&":return "bit_and"; case "|":return "bit_or"; case "~":return "bit_xor"; case "&~":return "bit_clear"
    case "<<":return "shift_left"; case ">>":return "shift_right"; case "&&":return "and"; case "||":return "or"
    }
    return ""
}

body_supported_operator :: proc(key,a,b:string) -> bool {
    if key=="" { return false }
    choices:=operator_choices(a,b); defer delete(choices)
    for choice in choices { if choice.key==key { return true } }
    return false
}

body_boolean_binary :: proc(op:string) -> bool {
    switch op { case "==","!=","<","<=",">",">=","&&","||","in","not_in": return true }
    return false
}

body_binary_label :: proc(op,key:string) -> string {
    switch op {
    case "in": return "Membership (in)"
    case "not_in": return "Non-membership (not_in)"
    case "..<": return "Half-open range (..<)"
    case "..=": return "Inclusive range (..=)"
    case "..": return "Range (..)"
    }
    if key!="" { return operator_label(key) }
    return op
}

// Only the gate joins the enclosing execution chain. Its body has its own
// entry and returns the right operand to the enclosing logical operator.
body_conditional_operand :: proc(b:^Body_Projection,l:^Body_Layout,right:^ast.Expr,left:Body_Value,op:string,depth:int) -> Body_Value {
    name:="Evaluate if true" if op=="&&" else "Evaluate if false"
    id:=body_node(b,l.scope,.ConditionalOperand,name,"bool",right)
    node_by_id(b.graph,id).operation=op
    body_execution_sockets(b,id)
    body_input(b,id,"left","bool",left)
    scope:=create_scope(b.project,b.graph,l.scope,id,name)
    node_by_id(b.graph,id).body_scope=scope
    body_exec(b,l.scope,id)

    inner:=body_layout(b,scope); defer delete(inner.rows)
    values:=body_expression(b,&inner,right,"bool",depth); defer delete(values)
    value:=Body_Value{type_name="?"}; if len(values)>0 { value=values[0] }
    returned:=body_node(b,scope,.Return,"Right operand result","bool",right)
    body_execution_sockets(b,returned,true)
    body_input(b,returned,"value","bool",value)
    body_place(b,&inner,returned,value.rank+1); body_exec(b,scope,returned)

    rank:=left.rank+1; body_place(b,l,id,rank)
    return body_output(b,id,"right","bool",rank)
}

body_builtin_operator :: proc(b:^Body_Projection,expr:^ast.Expr,target:^Catalog_Entry) -> string {
    // Only compiler builtins with no shadowing declaration become math nodes.
    // Ordinary procedure calls keep their call interface and Tab navigation.
    if target!=nil { return "" }
    name:=name_of(expr)
    if _,local:=body_binding(b,name); local { return "" }
    if body_symbol(b,expr)!=nil { return "" }
    switch name { case "len":return "length"; case "abs":return "abs"; case "min":return "min"; case "max":return "max"; case "clamp":return "clamp" }
    return ""
}

body_expression :: proc(b:^Body_Projection,l:^Body_Layout,expr:^ast.Expr,expected:="?",depth:=0,optional_ok:=false) -> [dynamic]Body_Value {
    result:[dynamic]Body_Value; if expr==nil { return result }
    if depth>48 { append(&result,body_source_value(b,l,expr,expected,"Source expression")); return result }
    #partial switch n in expr.derived {
    case ^ast.Paren_Expr: return body_expression(b,l,n.expr,expected,depth+1,optional_ok)
    case ^ast.Field_Value: return body_expression(b,l,n.value,expected,depth+1)
    case ^ast.Undef:
        append(&result,body_uninitialized_value(b,l,n,expected))
    case ^ast.Implicit:
        append(&result,body_context_value(b,l,n))
    case ^ast.Array_Type,^ast.Dynamic_Array_Type,^ast.Fixed_Capacity_Dynamic_Array_Type,^ast.Map_Type,^ast.Struct_Type:
        append(&result,body_composite_type(b,l,expr))
    case ^ast.Proc_Lit:
        append(&result,body_procedure_literal(b,l,n))
    case ^ast.Type_Assertion:
        return body_type_assertion(b,l,n,expected,depth+1,optional_ok)
    case ^ast.Ternary_If_Expr:
        return body_ternary(b,l,n,expected,depth+1)
    case ^ast.Ident:
        t:=body_known_type(b,expr); if n.name=="nil" && expected!="?" { t=expected }
        kind:=Node_Kind.Read; if n.name=="true" || n.name=="false" || n.name=="nil" { kind=.Literal }
        id:=body_node(b,l.scope,kind,n.name,t,expr); node:=node_by_id(b.graph,id)
        if binding,ok:=body_binding(b,n.name); ok {
            node.callee_id=binding.declaration; node.value=cat("Read ",n.name); node.operation="Local reference"
            if binding.declaration==0 && binding.constant { append(&b.forward_reads,Body_Forward_Read{id,binding.frame,n.name}) }
        }
        else if target:=body_symbol(b,expr); target!=nil { node.callee=target.key; node.operation="Global reference" }
        else if kind==.Read { node.operation="Unresolved reference" }
        append(&result,body_output(b,id,"value",t,0)); body_place(b,l,id,0)
    case ^ast.Implicit_Selector_Expr:
        append(&result,body_selector_value(b,l,n,expected))
    case ^ast.Basic_Lit:
        t:=body_literal_type(n.tok.text,expected); id:=body_node(b,l.scope,.Literal,n.tok.text,t,expr)
        if t=="string" {
            node:=node_by_id(b.graph,id)
            if value,err:=string_literal_value(n.tok.text); err=="" { node.name="String"; node.value=value }
            else { node.kind=.Source; node.name="Invalid string literal"; node.operation=err }
        }
        if t=="rune" { node_by_id(b.graph,id).name="Character" }
        append(&result,body_output(b,id,"value",t,0)); body_place(b,l,id,0)
    case ^ast.Call_Expr:
        if directive,ok:=n.expr.derived.(^ast.Basic_Directive); ok && directive.name=="load" && len(n.args)>0 {
            typ:="[]u8"
            if len(n.args)>1 { typ=source_slice(b.entry.file,n.args[1]) }
            else if expected=="string" || strings.has_prefix(expected,"[]") { typ=expected }
            id:=body_node(b,l.scope,.Call,"#load",typ,n); node_by_id(b.graph,id).operation="Load at compile time"
            body_default_input(b,id,"path","",source_slice(b.entry.file,n.args[0]))
            append(&result,body_output(b,id,"value",typ,0))
            if optional_ok { append(&result,body_output(b,id,"found","bool",0)) }
            body_place(b,l,id,0); return result
        }
        target:=body_call_target(b,n); name:=source_slice(b.entry.file,n.expr); params,results:[dynamic]Parameter
        signature:=body_callable_signature(b,n.expr); callee:Body_Value
        conversion:=body_composite_type(b,l,n.expr)
        math_key:=body_builtin_operator(b,n.expr,target); math_type:="?"
        if math_key!="" { math_type=body_numeric_argument_type(b,n.args,expected) }
        if signature!=nil {
            procedure:=body_expression(b,l,n.expr,"?",depth+1)
            if len(procedure)>0 { callee=procedure[0] }; delete(procedure)
            if _,literal:=ast.unparen_expr(n.expr).derived.(^ast.Proc_Lit); literal { name="Call procedure literal" }
            params=body_literal_parameters(b,signature.params); results=signature_params(b.entry.file,signature.results)
        } else if target!=nil && target.kind!=.Type {
            alias:=""; if selector,ok:=n.expr.derived.(^ast.Selector_Expr); ok { alias=name_of(selector.expr) }
            params=qualified_parameters(b.catalog,target,alias,target.params[:]); results=qualified_parameters(b.catalog,target,alias,target.results[:])
        }
        values:[dynamic]Body_Value; argument_indices:[dynamic]int; argument_labels:[dynamic]string; rank:=0; positional_index:=0
        if callee.node!=0 { rank=callee.rank+1 }
        if conversion.node!=0 { rank=conversion.rank+1 }
        for arg in n.args {
            index:=positional_index; expression:=arg; named:=false; label:=""
            if field,ok:=arg.derived.(^ast.Field_Value); ok {
                named=true; expression=field.value; label=source_slice(b.entry.file,field.field)
                index=max(len(params),positional_index)
                for param,j in params { if param.name==name_of(field.field) { index=j; break } }
            }
            t:="?"; if index<len(params) { t=params[index].type_name }
            if math_key!="" && body_untyped_numeric(expression) { t=math_type }
            value:=body_expression(b,l,expression,t,depth+1)
            if len(value)==0 { append(&value,Body_Value{}) }
            // Odin unpacks a positional multi-result expression into consecutive
            // parameters. Keep each returned socket, rather than dropping all
            // results after the first. Named arguments retain their explicit pin.
            count:=len(value); if named { count=1 }
            for item,j in value[:count] {
                target_index:=index+j; item_label:=label; if item_label=="" { item_label=fmt.aprintf("arg%d",target_index) }
                append(&values,item); append(&argument_indices,target_index); append(&argument_labels,item_label); rank=max(rank,item.rank+1)
            }
            if !named || len(params)==0 { positional_index+=count }; delete(value)
        }
        kind:=Node_Kind.Call; t:="?"
        if conversion.node!=0 { kind=.Cast; t=node_by_id(b.graph,conversion.node).type_name; name="Convert" }
        if signature==nil && (target!=nil && target.kind==.Type || body_scalar_type(name_of(n.expr))) { kind=.Cast; t=name }
        if math_key!="" && len(values)>0 {
            a_type:=values[0].type_name; same_types:=true
            for value in values { if value.type_name!=a_type { same_types=false } }
            choices:=operator_choices(a_type,a_type)
            for choice in choices { if same_types && choice.key==math_key && choice.arity==len(values) { kind=.Operator; t=a_type; if math_key=="length" { t="int" } } }
            delete(choices)
        }
        id:=body_node(b,l.scope,kind,name,t,expr); node:=node_by_id(b.graph,id)
        if conversion.node!=0 { node.operation="Type conversion" }
        else if signature!=nil { node.operation="Procedure value" }
        else if target!=nil { node.callee=target.key } else { node.callee=name; node.operation="Unresolved signature" }
        if kind==.Operator { node.operation=math_key; node.callee=""; if math_key=="length" { node.type_name=values[0].type_name; node.name=operator_family(node.type_name) } }
        if kind==.Call { body_execution_sockets(b,id) }
        if conversion.node!=0 { body_input(b,id,"type","typeid",conversion) }
        if callee.node!=0 { body_input(b,id,"procedure",callee.type_name,callee) }
        sockets:[dynamic]Id
        for param in params { append(&sockets,add_socket(b.project,&node_by_id(b.graph,id).inputs,param.name,param.type_name)) }
        for value,i in values {
            index:=argument_indices[i]
            if index>=len(sockets) { append(&sockets,add_socket(b.project,&node_by_id(b.graph,id).inputs,argument_labels[i],value.type_name)); index=len(sockets)-1 }
            body_link(b,value,id,sockets[index])
        }
        if kind==.Cast || kind==.Operator { append(&result,body_output(b,id,"value",t,rank)) }
        else if target!=nil || signature!=nil {
            for output in results { append(&result,body_output(b,id,output.name,output.type_name,rank)) }
        } else {
            // Only fixed-signature builtins are known without compiler checking.
            t="?"; builtin:=name_of(n.expr)
            if builtin=="len" || builtin=="cap" || builtin=="size_of" || builtin=="align_of" { t="int" }
            collection:=body_make_collection_type(b,n); if collection!="" { t=collection }
            append(&result,body_output(b,id,"result",t,rank))
            if collection!="" && optional_ok {
                node_by_id(b.graph,id).operation="Allocate collection"
                append(&result,body_output(b,id,"err","runtime.Allocator_Error",rank))
            }
        }
        body_place(b,l,id,rank); if kind==.Call { body_exec(b,l.scope,id) }; delete(values); delete(argument_indices); delete(argument_labels); delete(sockets); delete(params); delete(results)
    case ^ast.Comp_Lit:
        t:=source_slice(b.entry.file,n.type); if t=="" { t=expected }; if t=="" { t="?" }
        values:[dynamic]Body_Value; labels,types:[dynamic]string; rank:=0
        typ:Body_Value
        if inner:=ast.unparen_expr(n.type); inner!=nil { if structure,ok:=inner.derived.(^ast.Struct_Type); ok { typ=body_struct_type(b,l,structure,0); rank=typ.rank+1 } }
        local:=b.structures[t]; if binding,ok:=body_binding(b,t); ok { local=binding.struct_type }
        field_index,field_name:=0,0
        for elem,i in n.elems {
            expression:=elem; label:=fmt.aprintf("[%d]",i); et:=body_element_type(t)
            if field,ok:=elem.derived.(^ast.Field_Value); ok { expression=field.value; label=source_slice(b.entry.file,field.field); et=body_type_member(b,t,label) }
            else if local!=nil && local.fields!=nil && field_index<len(local.fields.list) {
                field:=local.fields.list[field_index]
                if field_name<len(field.names) { label=name_of(field.names[field_name]); et=source_slice(b.entry.file,field.type) }
                field_name+=1; if field_name>=len(field.names) { field_index+=1; field_name=0 }
            }
            else if et=="?" && body_implicit_selector(elem) { et=body_selector_key_type(b,t,bit_set_only=true) }
            value:=body_expression(b,l,expression,et,depth+1); first:Body_Value; if len(value)>0 { first=value[0]; rank=max(rank,first.rank+1) }
            if et=="?" && first.type_name!="" { et=first.type_name }; append(&values,first); append(&labels,label); append(&types,et); delete(value)
        }
        name:=cat("Construct ",t); if strings.has_prefix(t,"[") { name=cat("Array ",t) }
        id:=body_node(b,l.scope,.Construct,name,t,expr)
        if typ.node!=0 { node_by_id(b.graph,id).name="Construct struct"; body_input(b,id,"type","typeid",typ) }
        for value,i in values { body_input(b,id,labels[i],types[i],value) }
        append(&result,body_output(b,id,"value",t,rank)); body_place(b,l,id,rank); delete(values); delete(labels); delete(types)
    case ^ast.Binary_Expr:
        op:=n.op.text; membership:=op=="in" || op=="not_in"
        left_expected:="?"; untyped_left,untyped_right:=body_untyped_numeric(n.left),body_untyped_numeric(n.right)
        if (op=="..<" || op=="..=" || op=="..") && expected!="" && expected!="?" {
            left_expected=expected
        } else if body_implicit_selector(n.left) {
            if membership { left_expected=body_selector_key_type(b,body_known_type(b,n.right)) }
            else { left_expected=body_known_type(b,n.right) }
        } else if untyped_left && !membership {
            if n.op.text=="<<" || n.op.text==">>" { if operator_type_mask(expected)==OP_INTEGER { left_expected=expected } }
            else {
                right_type:=body_known_type(b,n.right)
                if !untyped_right && operator_type_mask(right_type)&OP_NUMERIC!=0 { left_expected=right_type }
                else if operator_type_mask(expected)&OP_NUMERIC!=0 { left_expected=expected }
                else if untyped_right && right_type=="f64" { left_expected="f64" }
            }
        }
        a:=body_expression(b,l,n.left,left_expected,depth+1); c:[dynamic]Body_Value
        left:=Body_Value{type_name="?"}; if len(a)>0 { left=a[0] }
        if op=="&&" || op=="||" { append(&c,body_conditional_operand(b,l,n.right,left,op,depth+1)) }
        else {
            t:=left.type_name; if membership { t="?" }
            if n.op.text=="<<" || n.op.text==">>" { t="uint" }
            c=body_expression(b,l,n.right,t,depth+1)
        }
        right:=Body_Value{type_name="?"}; if len(c)>0 { right=c[0] }
        key:=body_operator_key(op); kind:=Node_Kind.BinaryOperator; name:=body_binary_label(op,key)
        operation:=op; t:="?"
        if body_supported_operator(key,left.type_name,right.type_name) {
            kind=.Operator; operation=key; name=op; t=left.type_name
        } else if left.type_name==right.type_name && (op=="..<" || op=="..=" || op=="..") {
            t=left.type_name // The Range loop uses the endpoint type for its iterator.
        }
        if body_boolean_binary(op) { t="bool" }
        rank:=max(left.rank,right.rank)+1
        id:=body_node(b,l.scope,kind,name,left.type_name,expr); node_by_id(b.graph,id).operation=operation
        body_input(b,id,"a",left.type_name,left); body_input(b,id,"b",right.type_name,right)
        append(&result,body_output(b,id,"value",t,rank)); body_place(b,l,id,rank); delete(a); delete(c)
    case ^ast.Or_Else_Expr:
        return body_or_else(b,l,n,expected,depth+1)
    case ^ast.Selector_Expr:
        if target:=body_symbol(b,expr); target!=nil {
            t:=source_slice(target.file,target.declared_type); if t=="" { t=expected }
            id:=body_node(b,l.scope,.Read,source_slice(b.entry.file,expr),t,expr); node_by_id(b.graph,id).callee=target.key; node_by_id(b.graph,id).operation="Global reference"
            append(&result,body_output(b,id,"value",t,0)); body_place(b,l,id,0)
        } else {
            value:=body_expression(b,l,n.expr,"?",depth+1); t:=expected; rank:=0
            if len(value)>0 { known:=body_selector_member(b,n,value[0].type_name); if known!="?" { t=known }; rank=value[0].rank+1 }
            id:=body_node(b,l.scope,.Field,n.field.name,t,expr); node_by_id(b.graph,id).operation="Field read"
            if len(value)>0 { body_input(b,id,"struct",value[0].type_name,value[0]) }
            append(&result,body_output(b,id,"value",t,rank)); body_place(b,l,id,rank); delete(value)
        }
    case ^ast.Unary_Expr,^ast.Deref_Expr,^ast.Type_Cast,^ast.Auto_Cast:
        child:^ast.Expr; op:=""; t:=body_known_type(b,expr)
        #partial switch x in expr.derived {
        case ^ast.Unary_Expr: child=x.expr; op=x.op.text
        case ^ast.Deref_Expr: child=x.expr; op="^"
        case ^ast.Type_Cast: child=x.expr; op=cat("cast ",source_slice(b.entry.file,x.type))
        case ^ast.Auto_Cast: child=x.expr; op="auto_cast"; t=expected
        }
        // An ordinary variable Read already identifies the storage being
        // addressed. Fields, indexing, and other expressions retain their &
        // node because the address applies to that complete expression.
        if op=="&" {
            ident_expr:=child
            for ident_expr!=nil { if paren,ok:=ident_expr.derived.(^ast.Paren_Expr); ok { ident_expr=paren.expr } else { break } }
            if ident_expr!=nil { if ident,ok:=ident_expr.derived.(^ast.Ident); ok {
                binding,local:=body_binding(b,ident.name)
                global:=body_symbol(b,ident_expr)
                if local && binding.addressable || !local && global!=nil && global.kind==.Global {
                    values:=body_expression(b,l,child,"?",depth+1)
                    if len(values)==1 {
                        node:=node_by_id(b.graph,values[0].node)
                        if node!=nil && node.kind==.Read {
                            node.read_address=true; node.value=source_slice(b.entry.file,expr); node.source=location(expr)
                            output:=socket_by_id(node,values[0].socket,true)
                            output.name="address"; output.type_name=read_output_type(node); values[0].type_name=output.type_name
                            // Former & card: default Cast input/output, node,
                            // explicit input/output, and one input link.
                            for _ in 0..<6 { _=new_id(b.project) }
                            append(&result,values[0]); delete(values); return result
                        }
                    }
                    delete(values)
                }
            } }
        }
        child_expected:="?"; if body_untyped_numeric(child) && operator_type_mask(expected)&OP_NUMERIC!=0 { child_expected=expected }
        values:=body_expression(b,l,child,child_expected,depth+1); rank:=0; if len(values)>0 { rank=values[0].rank+1 }
        kind:=Node_Kind.Cast; operation:=op; input_type:=t
        if _,unary:=expr.derived.(^ast.Unary_Expr); unary && len(values)>0 {
            key:=body_operator_key(op,true)
            if body_supported_operator(key,values[0].type_name,values[0].type_name) { kind=.Operator; operation=key; input_type=values[0].type_name; if key!="not" { t=values[0].type_name } }
        }
        id:=body_node(b,l.scope,kind,op,input_type,expr); node_by_id(b.graph,id).operation=operation
        if len(values)>0 { body_input(b,id,"value",values[0].type_name,values[0]) }
        append(&result,body_output(b,id,"value",t,rank)); body_place(b,l,id,rank); delete(values)
    case ^ast.Slice_Expr:
        append(&result,body_slice(b,l,n,depth+1))
    case ^ast.Index_Expr:
        base:=body_expression(b,l,n.expr,"?",depth+1); key_type:="int"
        map_value:=""; is_map:=false
        if len(base)>0 { if key,item,ok:=body_map_index_types(b,base[0].type_name); ok { key_type=key; map_value=item; is_map=true } }
        if !is_map && body_implicit_selector(n.index) {
            key_type="?"; if len(base)>0 { key_type=body_selector_key_type(b,base[0].type_name) }
        }
        index:=body_expression(b,l,n.index,key_type,depth+1); rank:=0; t:=expected
        if len(base)>0 { t=body_index_type(base[0].type_name); rank=max(rank,base[0].rank+1) }; if len(index)>0 { rank=max(rank,index[0].rank+1) }
        if is_map { t=map_value }
        id:=body_node(b,l.scope,.Field,"Index",t,expr); node_by_id(b.graph,id).operation="Index read"
        if len(base)>0 { body_input(b,id,"collection",base[0].type_name,base[0]) }; if len(index)>0 { body_input(b,id,"index",index[0].type_name,index[0]) }
        append(&result,body_output(b,id,"value",t,rank))
        if is_map && optional_ok { append(&result,body_output(b,id,"ok","bool",rank)) }
        body_place(b,l,id,rank); delete(base); delete(index)
    case:
        append(&result,body_source_value(b,l,expr,expected,"Source expression"))
    }; return result
}

body_values :: proc(b:^Body_Projection,l:^Body_Layout,expressions:[]^ast.Expr,expected:[]string=nil) -> [dynamic]Body_Value {
    result:[dynamic]Body_Value
    optional_ok:=len(expressions)==1 && len(expected)==2
    for expr,i in expressions { t:="?"; if i<len(expected) { t=expected[i] }; values:=body_expression(b,l,expr,t,optional_ok=optional_ok); append(&result,..values[:]); delete(values) }
    return result
}
body_control_transfer :: proc(b:^Body_Projection,l:^Body_Layout,stmt:^ast.Branch_Stmt) {
    is_break:=stmt.tok.text=="break"
    kind:=Node_Kind.Break if is_break else Node_Kind.Continue
    name:="Break" if is_break else "Continue"
    label:=""; if stmt.label!=nil { label=stmt.label.name; name=cat(name," ",label) }
    id:=body_node(b,l.scope,kind,name,"",stmt)
    node:=node_by_id(b.graph,id); node.operation="Unresolved target"
    for target:=b.target; target!=nil; target=target.parent {
        if label!="" && label!=target.label { continue }
        if !target.is_loop && (!is_break || label=="" && !target.is_switch) { continue }
        owner:=node_by_id(b.graph,target.node)
        if is_break {
            node.break_target=owner.id
            what:="loop" if target.is_loop else owner.name
            node.operation=fmt.aprintf("Exit %s at line %d",what,owner.source.line)
        } else {
            node.continue_loop=owner.id
            node.operation=fmt.aprintf("Next iteration of loop at line %d",owner.source.line)
            if target.post!=nil { node.operation=fmt.aprintf("Resume at loop post on line %d",target.post.pos.line) }
        }
        break
    }
    body_execution_sockets(b,id,true); body_place(b,l,id,0); body_exec(b,l.scope,id)
}

body_loop_statements :: proc(b:^Body_Projection,scope,owner:Id,label:^ast.Expr,body,post:^ast.Stmt,condition_scope:Id=0,unconditional:=false) {
    loop:=Body_Control_Target{parent=b.target,node=owner,label=name_of(label),is_loop=true,post=post}
    b.target=&loop; defer { b.target=loop.parent }
    body_statement(b,body,scope)
    if post!=nil {
        start:=len(b.graph.nodes)
        body_statement(b,post,scope)
        // A call in the post runs before its assignment.
        for &node in b.graph.nodes[start:] {
            if node.scope==scope && flow_layout_execution_node(&node) {
                node_by_id(b.graph,owner).loop_post=node.id; break
            }
        }
    }
    body_close_iteration(b,owner,scope,condition_scope,unconditional)
}

body_statement :: proc(b:^Body_Projection,stmt:^ast.Stmt,scope:Id) {
    if stmt==nil { return }
    if block,ok:=stmt.derived.(^ast.Block_Stmt); ok {
        block_scope:=scope
        target:=Body_Control_Target{parent=b.target,label=name_of(block.label)}
        if target.label!="" {
            layout:=body_layout(b,scope); defer delete(layout.rows)
            id:=body_node(b,scope,.LabeledBlock,cat("Block ",target.label),"",stmt)
            block_scope=create_scope(b.project,b.graph,scope,id,target.label)
            node_by_id(b.graph,id).body_scope=block_scope
            body_execution_sockets(b,id); body_place(b,&layout,id,0); body_exec(b,scope,id)
            cursor:=b.cursors[scope]; cursor.y=max(cursor.y,layout.max_y); b.cursors[scope]=cursor
            target.node=id; b.target=&target
        }
        defer { b.target=target.parent }
        outer,previous_defer:=b.block,b.last_defer; b.block=stmt; b.last_defer=0
        defer { b.block=outer; b.last_defer=previous_defer }
        previous:=body_child_frame(b,block_scope)
        body_predeclare_constants(b,block)
        for child in block.stmts { body_statement(b,child,block_scope) }; b.frame=previous; return
    }
    l:=body_layout(b,scope); defer delete(l.rows)
    #partial switch n in stmt.derived {
    case ^ast.Empty_Stmt: return
    case ^ast.Defer_Stmt:
        id:=body_node(b,scope,.Defer,"Defer","",stmt)
        action:=create_scope(b.project,b.graph,scope,id,"Deferred action")
        node:=node_by_id(b.graph,id); node.body_scope=action; node.previous_defer=b.last_defer
        node.operation="On scope exit"
        if b.block!=nil { node.operation=fmt.aprintf("On exit from block at line %d",b.block.pos.line) }
        body_execution_sockets(b,id); body_place(b,&l,id,0); body_exec(b,scope,id)

        // Operand reads, calls and writes belong to the deferred execution.
        // The child sees current bindings but cannot introduce locals or
        // register another defer in the surrounding lexical block.
        enclosing_block,enclosing_target:=b.block,b.target
        previous:=body_child_frame(b,action)
        b.block=n.stmt; b.last_defer=0; b.target=nil
        body_statement(b,n.stmt,action)
        b.frame=previous; b.block=enclosing_block; b.target=enclosing_target; b.last_defer=id
    case ^ast.Branch_Stmt:
        if n.tok.text=="break" || n.tok.text=="continue" {
            body_control_transfer(b,&l,n)
        } else if n.tok.text=="fallthrough" {
            id:=body_node(b,scope,.Fallthrough,"Fallthrough","",stmt)
            for target:=b.target; target!=nil; target=target.parent {
                if target.is_switch { node_by_id(b.graph,id).next_case=target.next_case; break }
            }
            body_execution_sockets(b,id,true); body_place(b,&l,id,0); body_exec(b,scope,id)
        } else {
            id:=body_node(b,scope,.Source,cat("Source block: ",n.tok.text),"?",stmt)
            body_execution_sockets(b,id); body_place(b,&l,id,0); body_exec(b,scope,id)
        }
    case ^ast.Value_Decl:
        declared:=source_slice(b.entry.file,n.type); types:[dynamic]string; for _ in n.names { append(&types,declared) }
        typ:Body_Value
        if inner:=ast.unparen_expr(n.type); inner!=nil { if structure,ok:=inner.derived.(^ast.Struct_Type); ok { typ=body_struct_type(b,&l,structure,0) } }
        values:=body_values(b,&l,n.values,types[:]); delete(types)
        // Project all RHS values before adding bindings: inner `x := x` reads
        // the enclosing x, and multiple declarations are simultaneous.
        stores:[dynamic]Body_Binding; assignment_group:Id
        for name_expr,i in n.names {
            name:=name_of(name_expr); if name=="_" || name=="" { continue }
            t:=declared; value:Body_Value; if i<len(values) { value=values[i]; if t=="" { t=value.type_name } }; if t=="" { t="?" }
            kind:=Node_Kind.Variable; if len(n.values)==0 { kind=.Declare }
            rank:=value.rank+1; id:=body_node(b,scope,kind,name,t,stmt)
            if assignment_group==0 { assignment_group=id }; node_by_id(b.graph,id).assignment_group=assignment_group
            if kind==.Declare {
                node_by_id(b.graph,id).operation="Declare local"
                body_execution_sockets(b,id)
                // Keep the former unused initializer socket's allocation so
                // the declaration's value output and later source IDs survive.
                _=new_id(b.project)
                _=body_output(b,id,"value",t,rank); body_place(b,&l,id,rank); body_exec(b,scope,id)
            } else {
                node_by_id(b.graph,id).operation=n.is_mutable ? (n.type!=nil ? "=" : ":=") : "::"
                body_execution_sockets(b,id); body_input(b,id,"initial",t,value); _=body_output(b,id,"value",t,rank); body_place(b,&l,id,rank); body_exec(b,scope,id)
            }
            signature:=body_explicit_proc_type(n.type)
            if typ.node!=0 { body_input(b,id,"type","typeid",typ) }
            if signature==nil && len(n.names)==len(n.values) { signature=body_callable_signature(b,n.values[i]) }
            structure:^ast.Struct_Type
            constant_expr:^ast.Expr
            if !n.is_mutable && len(n.names)==len(n.values) { constant_expr=n.values[i]; structure=body_struct_initializer(b,constant_expr) }
            append(&stores,Body_Binding{name=name,type_name=t,declaration=id,frame=b.frame,addressable=n.is_mutable,constant=!n.is_mutable,proc_type=signature,struct_type=structure,constant_expr=constant_expr})
        }
        append(&b.bindings,..stores[:]); delete(stores); delete(values)
    case ^ast.Assign_Stmt:
        types:[dynamic]string; for lhs in n.lhs { append(&types,body_known_type(b,lhs)) }
        values:=body_values(b,&l,n.rhs,types[:]); delete(types)
        assignment_group:Id
        for lhs,i in n.lhs {
            name:=source_slice(b.entry.file,lhs); if name=="_" { continue }; binding,local:=body_binding(b,name_of(lhs)); value:Body_Value; if i<len(values) { value=values[i] }
            t:=body_known_type(b,lhs); if t=="?" && value.type_name!="" { t=value.type_name }
            rank:=value.rank+1; id:=body_node(b,scope,.Assign,name,t,stmt); node_by_id(b.graph,id).operation=n.op.text
            if assignment_group==0 { assignment_group=id }; node_by_id(b.graph,id).assignment_group=assignment_group
            if local { node_by_id(b.graph,id).callee_id=binding.declaration }
            body_execution_sockets(b,id); body_input(b,id,"value",t,value)
            // Compound assignments also read the old binding, explicitly.
            if n.op.text!="=" { old:=body_expression(b,&l,lhs,t); if len(old)>0 { body_input(b,id,"previous",t,old[0]); rank=max(rank,old[0].rank+1) }; delete(old) }
            _=body_output(b,id,"value",t,rank); body_place(b,&l,id,rank); body_exec(b,scope,id)
        }; delete(values)
    case ^ast.Return_Stmt:
        types:[dynamic]string; for output in b.results { append(&types,output.type_name) }; values:=body_values(b,&l,n.results,types[:]); delete(types)
        if len(n.results)==0 { for output in b.results {
            if binding,ok:=body_binding(b,output.name); ok {
                id:=body_node(b,scope,.Read,output.name,output.type_name,stmt); node:=node_by_id(b.graph,id)
                node.callee_id=binding.declaration; node.value=cat("Read ",output.name); node.operation="Named result reference"
                append(&values,body_output(b,id,"value",output.type_name,0)); body_place(b,&l,id,0)
            } else { append(&values,Body_Value{}) }
        } }
        rank:=0; for value in values { rank=max(rank,value.rank+1) }; id:=body_node(b,scope,.Return,"Return","",stmt); body_execution_sockets(b,id,true)
        for output,i in b.results { value:Body_Value; if i<len(values) { value=values[i] }; body_input(b,id,output.name,output.type_name,value) }
        for value,i in values { if i>=len(b.results) { body_input(b,id,fmt.aprintf("result%d",i),value.type_name,value) } }
        body_place(b,&l,id,rank); body_exec(b,scope,id); delete(values)
    case ^ast.Expr_Stmt:
        values:=body_expression(b,&l,n.expr); delete(values)
    case ^ast.Switch_Stmt,^ast.Type_Switch_Stmt:
        body_switch(b,&l,stmt)
    case ^ast.When_Stmt:
        body_when(b,&l,n)
    case ^ast.If_Stmt:
        previous:=body_child_frame(b,scope); body_statement(b,n.init,scope)
        // init statements have already advanced the enclosing execution cursor.
        l.base_y=b.cursors[scope].y; l.max_y=l.base_y
        condition:=body_expression(b,&l,n.cond,"bool"); rank:=0; if len(condition)>0 { rank=condition[0].rank+1 }
        id:=body_node(b,scope,.Branch,"If / Else","bool",stmt)
        if len(condition)>0 { body_link(b,condition[0],id,node_by_id(b.graph,id).branch_arms[0].condition_socket) }
        body_place(b,&l,id,rank); body_exec(b,scope,id)
        target:=Body_Control_Target{parent=b.target,node=id,label=name_of(n.label)}
        if target.label!="" { b.target=&target }; defer { b.target=target.parent }
        body:=node_by_id(b.graph,id).body_scope
        body_statement(b,n.body,body)
        // Odin represents `else if` as a nested If_Stmt. Project it as another
        // ordered arm, with init/calls in a lazy condition scope reached only
        // after previous conditions fail. Its locals remain visible to later
        // arms but do not escape the complete conditional statement.
        alternative:=n.else_stmt; condition_parent:=scope
        for alternative!=nil {
            elif,ok:=alternative.derived.(^ast.If_Stmt); if !ok { break }
            elif_scope,_:=add_branch_elif(b.project,b.graph,id); node:=node_by_id(b.graph,id); index:=branch_arm_for_scope(node,elif_scope)
            eval_scope:=create_scope(b.project,b.graph,condition_parent,id,fmt.aprintf("Else If %d condition",index)); node=node_by_id(b.graph,id)
            node.branch_arms[index].condition_scope=eval_scope; scope_by_id(b.graph,elif_scope).parent=eval_scope
            _=body_child_frame(b,eval_scope); body_statement(b,elif.init,eval_scope)
            eval_layout:=body_layout(b,eval_scope); values:=body_expression(b,&eval_layout,elif.cond,"bool")
            if len(values)>0 { body_link(b,values[0],id,node_by_id(b.graph,id).branch_arms[index].condition_socket) }; delete(values); delete(eval_layout.rows)
            body_statement(b,elif.body,elif_scope); condition_parent=eval_scope; alternative=elif.else_stmt
        }
        other:=node_by_id(b.graph,id).else_scope
        if condition_parent!=scope { scope_by_id(b.graph,other).parent=condition_parent }
        body_statement(b,alternative,other); b.frame=previous; delete(condition)
    case ^ast.For_Stmt:
        previous:=body_child_frame(b,scope); body_statement(b,n.init,scope); l.base_y=b.cursors[scope].y; l.max_y=l.base_y
        id:=body_node(b,scope,.While,"For / While","bool",stmt); body_execution_sockets(b,id); node_by_id(b.graph,id).operation="Condition evaluated for each iteration"
        add_socket(b.project,&node_by_id(b.graph,id).outputs,"Body","",.Execution)
        body:=node_by_id(b.graph,id).body_scope
        // The condition is its own nested expression chain so its calls do not
        // appear to be evaluated only once before entering the loop.
        condition_scope:Id
        if n.cond!=nil {
            condition_scope=create_scope(b.project,b.graph,scope,id,"Loop condition")
            test:=body_layout(b,condition_scope); condition:=body_expression(b,&test,n.cond,"bool")
            if len(condition)>0 { body_input(b,id,"condition","bool",condition[0]) }
            delete(test.rows); delete(condition)
        }
        body_place(b,&l,id,0); body_exec(b,scope,id)
        body_loop_statements(b,body,id,n.label,n.body,n.post,condition_scope,n.cond==nil); b.frame=previous
    case ^ast.Range_Stmt:
        previous:=body_child_frame(b,scope); body_statement(b,n.init,scope); l.base_y=b.cursors[scope].y; l.max_y=l.base_y
        values:=body_expression(b,&l,n.expr); rank:=0; t:="?"; if len(values)>0 { rank=values[0].rank+1; t=values[0].type_name }
        id:=body_node(b,scope,.Range,"Range","?",stmt); body_execution_sockets(b,id)
        add_socket(b.project,&node_by_id(b.graph,id).outputs,"Body","",.Execution)
        if len(values)>0 { body_input(b,id,"iterable",t,values[0]) }
        body:=node_by_id(b.graph,id).body_scope; inner:=body_child_frame(b,body)
        first,second:=body_iteration_types(t)
        if interval,ok:=n.expr.derived.(^ast.Binary_Expr); ok && (interval.op.text=="..<" || interval.op.text=="..=" || interval.op.text=="..") { first=t; second="int" }
        for value,i in n.vals { name:=name_of(value); if name=="" || name=="_" { continue }; vt:=first; if i>0 { vt=second }
            _=body_output(b,id,name,vt,rank); append(&b.bindings,Body_Binding{name=name,type_name=vt,declaration=id,frame=b.frame})
        }
        body_place(b,&l,id,rank); body_exec(b,scope,id); body_loop_statements(b,body,id,n.label,n.body,nil); b.frame=inner; b.frame=previous; delete(values)
    case:
        id:=body_node(b,scope,.Source,"Source block","?",stmt); body_execution_sockets(b,id); body_place(b,&l,id,0); body_exec(b,scope,id)
    }
    cursor:=b.cursors[scope]; cursor.y=max(cursor.y,l.max_y); b.cursors[scope]=cursor
}
