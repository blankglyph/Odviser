package engine

import "core:fmt"
import "core:strings"
import "core:encoding/json"
import "core:os"

FORMAT_VERSION :: 2
Id :: distinct u64
Vec2 :: [2]f32
Socket_Kind :: enum { Value, Execution }
Node_Kind :: enum { Entry, Literal, Add, Subtract, Multiply, Divide, Compare, Cast, Variable, Read, Assign, Call, Branch, While, Range, Return, Construct, Field, Reroute, Frame, Source, Operator, Declare, TypeDefinition, ImportDefinition, ConditionalOperand, BinaryOperator, ImplicitSelector, Defer, Slice, Continue, Context, Break, MapType, LabeledBlock, Switch, TypeSwitch, CaseMatch, SwitchCase, Fallthrough, Ternary, TypeAssertion, DynamicArrayType, ArrayType, SliceType, ProcedureLiteral, When, OrElse, StructType, Uninitialized }
Parameter :: struct { id: Id, name, type_name: string }
Socket :: struct { id: Id, name, type_name: string, kind: Socket_Kind, default_value: string, has_default: bool, default_value_bytes: []u8 }
// Arms enter owned lexical scopes and reconverge at the Branch's join_node.
Branch_Arm :: struct {
    condition_socket, output_socket, scope: Id,
    // Source-only lazy init/call scope for an else-if condition. Zero means
    // the condition is an ordinary expression in the surrounding scope.
    condition_scope: Id,
}
Node :: struct {
    id, scope: Id,
    kind: Node_Kind,
    position: Vec2,
    layout_origin: Maybe(Vec2) `json:"layout_origin,omitempty"`,
    size: Vec2,
    inputs, outputs: [dynamic]Socket,
    name, value, type_name, operation: string,
    // String values stay decoded; optional source spelling preserves quoted
    // and raw literals, including invalid drafts, without changing old JSON.
    literal_source_mode: bool,
    literal_source: string,
    // JSON strings require UTF-8; the persistence encoder uses byte arrays for
    // a value containing arbitrary Odin byte escapes, then restores value.
    value_bytes: []u8,
    // A Read can expose the selected variable's storage rather than its value.
    // Keep type_name as the variable type; only the output becomes a pointer.
    read_address: bool,
    callee_id: Id,
    callee, import_path, import_alias: string,
    body_scope, else_scope: Id,
    when_condition_scope: Id `json:"when_condition_scope,omitempty"`,
    when_declarations: [dynamic]Parameter `json:"when_declarations,omitempty"`,
    branch_arms: [dynamic]Branch_Arm,
    join_node, assignment_group: Id,
    // Lexical control targets support navigation as well as source execution wires.
    continue_loop: Id `json:"continue_loop,omitempty"`,
    break_target: Id `json:"break_target,omitempty"`,
    next_case: Id `json:"next_case,omitempty"`,
    loop_post: Id `json:"loop_post,omitempty"`,
    previous_defer: Id `json:"previous_defer,omitempty"`,
    stores_expanded: bool,
    collapsed: bool,
    source: Source_Location,
    archived_operator_inputs: [dynamic]Socket,
    operator_hidden_links: [dynamic]Link,
}
Link :: struct {
    id, from_node, from_socket, to_node, to_socket: Id,
    broken: bool,
    loop_back: bool `json:"loop_back,omitempty"`,
}
Scope :: struct {
    id, parent, owner, entry: Id, name: string,
    named_results: [dynamic]Parameter `json:"named_results,omitempty"`,
}
Graph :: struct {
    id: Id,
    name, package_dir, package_name: string,
    // Empty keeps the historical package-level generated file. Explorer-created
    // procedures use a selected Odin file and preserve its handwritten text.
    source_file: string,
    params, results: [dynamic]Parameter,
    root_scope: Id,
    scopes: [dynamic]Scope,
    nodes: [dynamic]Node,
    links: [dynamic]Link,
    pan: Vec2,
    zoom: f32,
    read_only: bool,
}
Type_Kind :: enum { Struct, Enum }
Type_Declaration :: struct { id: Id, name, package_dir, package_name: string, kind: Type_Kind, fields: [dynamic]Parameter, values: [dynamic]string }
Collection :: struct { name, path: string }
Analysis_Exclusions :: struct {
    paths:[]string, tests:bool,
    include_git_ignored:bool `json:"include_git_ignored,omitempty"`,
}
Config :: struct {
    exclusions:Analysis_Exclusions `json:"exclusions,omitempty"`,
    compiler, entry_package, working_directory, target, odin_root: string,
    library_roots: [dynamic]string,
    loaded_packages: [dynamic]string,
    collections: [dynamic]Collection,
    defines, run_arguments: [dynamic]string,
}
Annotation :: struct { key, tags, notes: string, favorite: bool }
Symbol_Documentation :: struct { key, text: string }
Generated_Record :: struct { path: string, content_hash: u64 }
Node_Layout :: struct { id:Id, position:Vec2, collapsed:bool, stores_expanded:bool }
View_Layout :: struct {
    key:string, pan:Vec2, zoom:f32, nodes:[dynamic]Node_Layout,
    // Parallel to nodes for relationship maps, whose IDs follow projection order.
    relationship_keys:[dynamic]string `json:"relationship_keys,omitempty"`,
}
Workspace_Layout :: struct { left_width,right_width,bottom_height:f32, active_graph:Id }
Project :: struct {
    version: int,
    exploration_source: string,
    next_id: Id,
    config: Config,
    graphs: [dynamic]Graph,
    types: [dynamic]Type_Declaration,
    annotations: [dynamic]Annotation,
    documentation: [dynamic]Symbol_Documentation `json:"documentation,omitempty"`,
    generated: [dynamic]Generated_Record,
    layouts: [dynamic]View_Layout,
    workspace: Workspace_Layout,
}
Source_Location :: struct { file: string, line, column, offset, end_offset: int }
Diagnostic :: struct { graph, node: Id, message: string, source: Source_Location, warning: bool }
Source_Map :: struct { file: string, line, last_line: int, graph, node: Id }
Generated_File :: struct { path, content: string, mappings: [dynamic]Source_Map, source_merge:bool, original_content:string }

new_project :: proc() -> Project {
    compiler:=os.get_env("ODVISER_COMPILER",context.allocator); if compiler=="" { compiler="odin" }
    return Project{version=FORMAT_VERSION, next_id=1, config=Config{compiler=compiler, entry_package=".", working_directory=".", target=""}}
}
new_id :: proc(p: ^Project) -> Id { id := p.next_id; p.next_id += 1; return id }
graph_by_id :: proc(p: ^Project, id: Id) -> ^Graph { for &g in p.graphs { if g.id == id { return &g } }; return nil }
node_by_id :: proc(g: ^Graph, id: Id) -> ^Node { for &n in g.nodes { if n.id == id { return &n } }; return nil }
scope_by_id :: proc(g: ^Graph, id: Id) -> ^Scope { for &s in g.scopes { if s.id == id { return &s } }; return nil }
socket_by_id :: proc(n: ^Node, id: Id, output: bool) -> ^Socket {
    if n == nil { return nil }
    if output { for &s in n.outputs { if s.id == id { return &s } } } else { for &s in n.inputs { if s.id == id { return &s } } }
    return nil
}
add_socket :: proc(p: ^Project, list: ^[dynamic]Socket, name, type_name: string, kind := Socket_Kind.Value) -> Id {
    id := new_id(p); append(list, Socket{id=id, name=strings.clone(name), type_name=strings.clone(type_name), kind=kind}); return id
}
create_scope :: proc(p: ^Project, g: ^Graph, parent, owner: Id, name: string) -> Id {
    id := new_id(p)
    n := Node{id=new_id(p), scope=id, kind=.Entry, name=name, position={-360, 0}}
    add_socket(p, &n.outputs, "then", "", .Execution)
    append(&g.nodes, n)
    append(&g.scopes, Scope{id=id, parent=parent, owner=owner, entry=n.id, name=name})
    return id
}
create_graph :: proc(p: ^Project, name, package_dir, package_name: string) -> Id {
    g := Graph{id=new_id(p), name=name, package_dir=package_dir, package_name=package_name, zoom=1}
    g.root_scope = create_scope(p, &g, 0, 0, "Inputs")
    append(&p.graphs, g); return g.id
}
create_node :: proc(p: ^Project, g: ^Graph, kind: Node_Kind, scope: Id, pos: Vec2, type_name := "i32") -> Id {
    n := Node{id=new_id(p), kind=kind, scope=scope, position=pos, type_name=type_name, name=fmt.aprintf("%v", kind)}
    #partial switch kind {
    case .Literal:
        n.value="0"; if type_name=="string" { n.name="String"; n.value="" }
        if type_name=="rune" { n.name="Character"; n.value="'A'"; n.literal_source_mode=true }
        add_socket(p, &n.outputs, "value", type_name)
    case .Operator:
        n.operation="add"; if type_name=="bool" { n.operation="and" }; if type_name=="string" { n.operation="equal" }
    case .Add, .Subtract, .Multiply, .Divide, .Compare:
        add_socket(p, &n.inputs, "a", type_name); add_socket(p, &n.inputs, "b", type_name)
        n.operation="=="; out := type_name; if kind==.Compare { out="bool" }; add_socket(p, &n.outputs, "value", out)
    case .Cast: add_socket(p, &n.inputs, "value", "?"); add_socket(p, &n.outputs, "value", type_name)
    case .Read: n.name="value"; add_socket(p, &n.outputs, "value", type_name)
    case .Variable, .Assign:
        n.name="value"; input:="initial"; if kind==.Assign { input="value" }
        add_socket(p, &n.inputs, "exec", "", .Execution)
        add_socket(p, &n.outputs, "then", "", .Execution)
        add_socket(p, &n.inputs, input, type_name); add_socket(p, &n.outputs, "value", type_name)
    case .Declare:
        n.name="value"
        add_socket(p, &n.inputs, "exec", "", .Execution)
        add_socket(p, &n.outputs, "then", "", .Execution)
        add_socket(p, &n.outputs, "value", type_name)
    case .Field: n.value="field"; add_socket(p, &n.inputs, "struct", "?"); add_socket(p, &n.outputs, "value", type_name)
    case .Construct: add_socket(p, &n.outputs, "value", type_name)
    case .Reroute: add_socket(p, &n.inputs, "value", type_name); add_socket(p, &n.outputs, "value", type_name)
    case .Frame: n.size={640,360}; n.operation="640,360"
    case .Source,.TypeDefinition,.ImportDefinition,.ConditionalOperand,.BinaryOperator,.ImplicitSelector,.Defer,.Slice,.Continue,.Context,.Break,.MapType,.LabeledBlock,.Switch,.TypeSwitch,.CaseMatch,.SwitchCase,.Fallthrough,.Ternary,.TypeAssertion,.DynamicArrayType,.ArrayType,.SliceType,.ProcedureLiteral,.When,.OrElse,.StructType,.Uninitialized:
    case .Entry: add_socket(p, &n.outputs, "then", "", .Execution)
    case:
        add_socket(p, &n.inputs, "exec", "", .Execution)
        if kind != .Return && kind != .Branch { add_socket(p, &n.outputs, "then", "", .Execution) }
        #partial switch kind {
        case .Branch, .While: add_socket(p, &n.inputs, "condition", "bool")
        case .Range:
            n.name="index"; add_socket(p, &n.inputs, "start", type_name); add_socket(p, &n.inputs, "end", type_name)
            add_socket(p, &n.outputs, "index", type_name)
        case .Return: for param in g.results { add_socket(p, &n.inputs, param.name, param.type_name) }
        case: // Calls get their sockets from a procedure signature.
        }
    }
    id := n.id; append(&g.nodes, n)
    if kind==.Operator { _=configure_operator(p,g,id,type_name,n.operation) }
    if kind==.Branch || kind==.While || kind==.Range {
        body := create_scope(p,g,scope,id,"Body")
        other: Id; if kind==.Branch { other=create_scope(p,g,scope,id,"Else") }
        node_by_id(g,id).body_scope=body; node_by_id(g,id).else_scope=other
        if kind==.Branch { initialize_branch_arms(p,g,id); position_new_branch_arms(g,id) }
    }
    return id
}
within_scope :: proc(g: ^Graph, child, parent: Id) -> bool {
    child := child
    for i:=0; child!=0 && i<=len(g.scopes); i+=1 {
        if child==parent { return true }; s:=scope_by_id(g,child); if s==nil { return false }; child=s.parent
    }; return false
}
compatible :: proc(a,b: string) -> bool { return a==b || a=="?" || b=="?" }
incoming :: proc(g: ^Graph, node, socket: Id) -> ^Link { for &l in g.links { if !l.broken && l.to_node==node && l.to_socket==socket { return &l } }; return nil }
sequential_execution_socket :: proc(n:^Node,s:^Socket) -> bool {
    if n==nil || s==nil || s.kind!=.Execution || terminal_execution(n.kind) { return false }
    if inline_loop(n) { return s.name=="Exit" }
    return !is_branch_selector(n) || s.name=="then"
}
outgoing_exec :: proc(g: ^Graph, node: Id) -> ^Link {
    n:=node_by_id(g,node); if n==nil { return nil }
    for &l in g.links {
        if l.broken || l.loop_back || l.from_node!=node { continue }
        if sequential_execution_socket(n,socket_by_id(n,l.from_socket,true)) { return &l }
    }
    return nil
}
path_exists :: proc(g: ^Graph, start, target: Id, kind: Socket_Kind, depth:=0) -> bool {
    if start==target { return true }; if depth>len(g.nodes) { return false }
    for l in g.links { if l.broken || l.loop_back || l.from_node!=start { continue }; s:=socket_by_id(node_by_id(g,start),l.from_socket,true)
        if s!=nil && s.kind==kind && path_exists(g,l.to_node,target,kind,depth+1) { return true }
    }; return false
}
connection_error :: proc(g: ^Graph, from_node, from_socket, to_node, to_socket: Id) -> string {
    a,b:=node_by_id(g,from_node),node_by_id(g,to_node)
    out,input:=socket_by_id(a,from_socket,true),socket_by_id(b,to_socket,false)
    if a==nil || b==nil || out==nil || input==nil { return "Socket or node no longer exists" }
    if out.kind!=input.kind { return "Execution and value sockets cannot connect" }
    if !compatible(out.type_name,input.type_name) { return "Socket types differ; use an explicit cast" }
    if out.kind==.Execution {
        if err:=execution_route_error(g,a.id,out.id,b.id,input.id); err!="" { return err }
        for link in g.links { if !link.broken && link.from_node==a.id && link.from_socket==out.id { return "Execution output already connected" } }
    } else {
        if !within_scope(g,b.scope,a.scope) { return "Value is outside the consuming scope" }
        if a.kind==.Range && !within_scope(g,b.scope,a.body_scope) { return "Loop index is only available inside its body" }
    }
    if incoming(g,b.id,input.id)!=nil && (out.kind!=.Execution || !execution_additional_input_valid(g,a.id,out.id,b.id,input.id)) { return "Input already connected" }
    if path_exists(g,b.id,a.id,out.kind) { return "Connection would create a cycle" }
    return ""
}
connect :: proc(p: ^Project, g: ^Graph, a,ao,b,bi: Id) -> string {
    if g.read_only { return "Source graphs are read-only" }; err:=connection_error(g,a,ao,b,bi); if err!="" { return err }
    na,nb:=node_by_id(g,a),node_by_id(g,b); output:=socket_by_id(na,ao,true)
    if output.kind==.Execution {
        if index:=branch_arm_for_output(na,ao); index>=0 && na.branch_arms[index].scope!=0 && nb.scope==na.scope && nb.id!=na.join_node && execution_node_can_enter_arm(g,nb) {
            nb.scope=na.branch_arms[index].scope
        }
        if na.scope!=nb.scope && branch_arm_for_output(na,ao)<0 {
            if owner:=execution_exit_branch(g,na.scope,nb.scope); owner!=0 { if err=branch_set_join(p,g,owner,b); err!="" { return err } }
        } else if branch_arm_for_output(na,ao)>=0 && nb.scope!=na.branch_arms[branch_arm_for_output(na,ao)].scope {
            if err=branch_set_join(p,g,a,b); err!="" { return err }
        }
        for link in g.links { if !link.broken && link.from_node==a && link.from_socket==ao && link.to_node==b && link.to_socket==bi { return "" } }
    }
    append(&g.links,Link{id=new_id(p),from_node=a,from_socket=ao,to_node=b,to_socket=bi})
    return ""
}
connect_exec :: proc(p: ^Project,g:^Graph,a,b:Id) -> string {
    na,nb:=node_by_id(g,a),node_by_id(g,b); if na==nil || nb==nil { return "Missing node" }
    if g.read_only { return "Source graphs are read-only" }
    if is_branch_selector(na) { return branch_set_join(p,g,a,b) }
    if na.kind==.Entry {
        if scope:=scope_by_id(g,na.scope); scope!=nil {
            if owner:=node_by_id(g,scope.owner); is_branch_selector(owner) {
                for arm in owner.branch_arms { if arm.scope==na.scope {
                    previous:=branch_arm_start(g,owner,branch_arm_for_scope(owner,na.scope))
                    if previous!=0 && previous==owner.join_node {
                        for i:=len(g.links)-1;i>=0;i-=1 { if g.links[i].from_node==owner.id && g.links[i].from_socket==arm.output_socket { ordered_remove(&g.links,i) } }
                    }
                    for input in nb.inputs { if input.kind==.Execution {
                        err:=connect(p,g,owner.id,arm.output_socket,b,input.id); if err!="" { return err }
                        if owner.join_node!=0 { return branch_set_join(p,g,owner.id,owner.join_node) }; return ""
                    } }
                } }
            }
        }
    }
    for o in na.outputs { for i in nb.inputs { if o.kind==.Execution && i.kind==.Execution { return connect(p,g,a,o.id,b,i.id) } } }; return "Missing execution socket"
}
connect_value :: proc(p:^Project,g:^Graph,a:Id,out_index:int,b:Id,in_index:int) -> string {
    na,nb:=node_by_id(g,a),node_by_id(g,b); if na==nil || nb==nil { return "Missing node" }
    oi,ii: Id; x:=0; for s in na.outputs { if s.kind==.Value { if x==out_index { oi=s.id }; x+=1 } }
    x=0; for s in nb.inputs { if s.kind==.Value { if x==in_index { ii=s.id }; x+=1 } }
    return connect(p,g,a,oi,b,ii)
}
sync_sockets :: proc(p:^Project,list:^[dynamic]Socket,params:[]Parameter) {
    old:=list^; result: [dynamic]Socket
    for s in old { if s.kind==.Execution { append(&result,s) } }
    for param in params {
        item:Socket; for s in old { if s.kind==.Value && s.name==param.name && s.type_name==param.type_name { item=s; break } }
        if item.id==0 { item=Socket{id=new_id(p),name=strings.clone(param.name),type_name=strings.clone(param.type_name)} }; append(&result,item)
    }; list^=result
}
sync_signature :: proc(p:^Project,graph_id:Id) {
    target:=graph_by_id(p,graph_id); if target==nil { return }
    entry:=node_by_id(target,scope_by_id(target,target.root_scope).entry)
    sync_sockets(p,&entry.outputs,target.params[:])
    for &n in target.nodes { if n.kind==.Return { sync_sockets(p,&n.inputs,target.results[:]) } }
    for &g in p.graphs {
        for &n in g.nodes { if n.kind==.Call && n.callee_id==graph_id {
            if n.name==n.callee { n.name=target.name }; n.callee=target.name
            n.import_path=""; n.import_alias=""
            if g.package_dir!=target.package_dir { n.import_path,_=relative_path(g.package_dir,target.package_dir); n.import_alias=target.package_name }
            params:=procedure_parameters(p,target,&g,target.params[:]); results:=procedure_parameters(p,target,&g,target.results[:])
            sync_sockets(p,&n.inputs,params[:]); sync_sockets(p,&n.outputs,results[:])
        } }
        for &l in g.links { a,b:=node_by_id(&g,l.from_node),node_by_id(&g,l.to_node); ao,bi:=socket_by_id(a,l.from_socket,true),socket_by_id(b,l.to_socket,false)
            l.broken=ao==nil || bi==nil; if !l.broken { l.broken=ao.kind!=bi.kind || !compatible(ao.type_name,bi.type_name) }
        }
    }
}
procedure_parameters :: proc(p:^Project,target,caller:^Graph,params:[]Parameter) -> [dynamic]Parameter {
    types:Catalog
    for t in p.types { if t.package_dir==target.package_dir { append(&types.entries,Catalog_Entry{kind=.Type,name=t.name,package_path=target.package_dir}) } }
    entry:=Catalog_Entry{package_path=target.package_dir}; alias:=""; if caller.package_dir!=target.package_dir { alias=target.package_name }
    return qualified_parameters(&types,&entry,alias,params)
}
create_call :: proc(p:^Project,g:^Graph,scope:Id,pos:Vec2,callee_id:Id,name:string,params,results:[]Parameter,import_path:="",import_alias:="") -> Id {
    id:=create_node(p,g,.Call,scope,pos); n:=node_by_id(g,id)
    n.callee_id=callee_id; n.callee=strings.clone(name); n.name=n.callee; n.import_path=strings.clone(import_path); n.import_alias=strings.clone(import_alias)
    sync_sockets(p,&n.inputs,params); sync_sockets(p,&n.outputs,results); return id
}
delete_node :: proc(g:^Graph,id:Id) {
    n:=node_by_id(g,id); if n==nil || n.kind==.Entry || g.read_only { return }
    scopes: [dynamic]Id; for s in g.scopes { if s.owner==id { append(&scopes,s.id) } }
    ids: [dynamic]Id; append(&ids,id)
    for other in g.nodes { for s in scopes { if s!=0 && within_scope(g,other.scope,s) { append(&ids,other.id); break } } }
    for nid in ids {
        for &other in g.nodes { if other.join_node==nid { other.join_node=0 }; if (other.kind==.Read || other.kind==.Assign) && other.callee_id==nid { other.callee_id=0 }; for i:=len(other.operator_hidden_links)-1; i>=0; i-=1 { link:=other.operator_hidden_links[i]; if link.from_node==nid || link.to_node==nid { ordered_remove(&other.operator_hidden_links,i) } } }
        for i:=len(g.links)-1; i>=0; i-=1 { if g.links[i].from_node==nid || g.links[i].to_node==nid { ordered_remove(&g.links,i) } }
        for i:=len(g.nodes)-1; i>=0; i-=1 { if g.nodes[i].id==nid { ordered_remove(&g.nodes,i) } }
        for i:=len(g.scopes)-1; i>=0; i-=1 { if g.scopes[i].owner==nid { ordered_remove(&g.scopes,i) } }
    }
}
valid_identifier :: proc(s:string) -> bool {
    if len(s)==0 { return false }
    for c,i in s { if !(c=='_' || c>='a'&&c<='z' || c>='A'&&c<='Z' || i>0&&c>='0'&&c<='9') { return false } }
    for word in ([]string{"if","else","for","proc","package","import","return","when","switch","case","struct","enum","union","map","defer","context","using","break","continue","nil","true","false","do","foreign","distinct","cast","transmute","in"}) { if s==word { return false } }; return true
}
snapshot :: proc(p:^Project) -> []u8 { data,_:=marshal_project(p); return data }
restore :: proc(data:[]u8,p:^Project,allocator:=context.allocator) -> bool {
    context.allocator=allocator
    if json.unmarshal(data,p)!=nil { return false }
    restore_literal_bytes(p)
    return normalize_project(p)
}
History :: struct { undo,redo: [dynamic][]u8 }
checkpoint :: proc(h:^History,p:^Project) { append(&h.undo,snapshot(p)); if len(h.undo)>64 { delete(h.undo[0]); ordered_remove(&h.undo,0) }; for x in h.redo { delete(x) }; clear(&h.redo) }
undo :: proc(h:^History,p:^Project,restore_allocator:=context.allocator) -> bool { if len(h.undo)==0 { return false }; append(&h.redo,snapshot(p)); data:=pop(&h.undo); ok:=restore(data,p,restore_allocator); delete(data); return ok }
redo :: proc(h:^History,p:^Project,restore_allocator:=context.allocator) -> bool { if len(h.redo)==0 { return false }; append(&h.undo,snapshot(p)); data:=pop(&h.redo); ok:=restore(data,p,restore_allocator); delete(data); return ok }
clear_history :: proc(h:^History) { for data in h.undo { delete(data) }; for data in h.redo { delete(data) }; delete(h.undo); delete(h.redo); h^={} }
fuzzy_match :: proc(query,text:string) -> bool {
    return fuzzy_match_lowered(strings.to_lower(query,context.temp_allocator),strings.to_lower(text,context.temp_allocator))
}
fuzzy_match_lowered :: proc(query,text:string) -> bool {
    if query=="" { return true }
    matched:=0
    for c in text {
        if c!=rune(query[matched]) { continue }
        matched+=1
        if matched==len(query) { return true }
    }
    return false
}
cat :: proc(parts:..string) -> string { return strings.concatenate(parts) }

// Private navigation state displayed on top of the shared layout. The caller
// owns this baseline and discards it when the projection changes.
Layout_Baseline :: struct {
    private_camera:bool,
    pan:Vec2,
    zoom:f32,
    nodes:[]struct { displayed,shared:Node_Layout },
}

store_layout :: proc(p:^Project,key:string,g:^Graph,restored:^Layout_Baseline=nil,relationships:=false) {
    layout:^View_Layout
    for &existing in p.layouts { if existing.key==key { layout=&existing; break } }
    if layout==nil { append(&p.layouts,View_Layout{key=strings.clone(key),pan=g.pan,zoom=g.zoom}); layout=&p.layouts[len(p.layouts)-1] }
    if restored==nil || !restored.private_camera || g.pan!=restored.pan || g.zoom!=restored.zoom {
        layout.pan=g.pan; layout.zoom=g.zoom
        if restored!=nil { restored.private_camera=false }
    }
    // A recursive caller can display an older arrangement. Publish only the
    // fields edited since Back or the last save, preserving deeper edits.
    clear(&layout.nodes)
    if relationships { resize(&layout.relationship_keys,len(g.nodes)) }
    for n,i in g.nodes {
        if relationships && layout.relationship_keys[i]!=n.callee { layout.relationship_keys[i]=strings.clone(n.callee) }
        item:=Node_Layout{n.id,n.position,n.collapsed,n.stores_expanded}
        if restored!=nil && i<len(restored.nodes) && restored.nodes[i].displayed.id==n.id {
            base:=&restored.nodes[i]
            if item.position!=base.displayed.position { base.shared.position=item.position }
            if item.collapsed!=base.displayed.collapsed { base.shared.collapsed=item.collapsed }
            if item.stores_expanded!=base.displayed.stores_expanded { base.shared.stores_expanded=item.stores_expanded }
            base.displayed=item
            item=base.shared
        }
        append(&layout.nodes,item)
    }
}
apply_layout :: proc(p:^Project,key:string,g:^Graph) -> bool {
    for layout in p.layouts { if layout.key!=key { continue }; g.pan=layout.pan; g.zoom=clamp(layout.zoom,0.05,2.5)
        if len(layout.relationship_keys)>0 {
            if len(layout.relationship_keys)!=len(layout.nodes) { return true }
            // Reuse positions only for the same card, even when the view
            // key is unchanged and new neighbors have reused old IDs.
            by_key:map[string]^Node
            for item,i in layout.nodes {
                name:=layout.relationship_keys[i]
                n:^Node
                if i<len(g.nodes) && g.nodes[i].id==item.id && g.nodes[i].callee==name {
                    n=&g.nodes[i]
                } else if name!="" {
                    if by_key==nil {
                        by_key=make(map[string]^Node,len(g.nodes),context.temp_allocator)
                        for &node in g.nodes { by_key[node.callee]=nil if node.callee in by_key else &node }
                    }
                    n=by_key[name]
                }
                if n!=nil { n.position=item.position; n.collapsed=item.collapsed; n.stores_expanded=item.stores_expanded }
            }
            return true
        }
        for item in layout.nodes { if n:=node_by_id(g,item.id); n!=nil { n.position=item.position; n.collapsed=item.collapsed; n.stores_expanded=item.stores_expanded } }; return true
    }; return false
}

duplicate_nodes :: proc(p:^Project,g:^Graph,selected:[]Id) -> [dynamic]Id {
    result:[dynamic]Id; if g.read_only { return result }
    originals:=make([]Node,len(g.nodes),context.temp_allocator); copy(originals,g.nodes[:])
    scopes:=make([]Scope,len(g.scopes),context.temp_allocator); copy(scopes,g.scopes[:])
    links:=make([]Link,len(g.links),context.temp_allocator); copy(links,g.links[:])
    chosen:=make(map[Id]bool,context.temp_allocator); remap:=make(map[Id]Id,context.temp_allocator)
    for id in selected { if n:=node_by_id(g,id); n!=nil && n.kind!=.Entry { chosen[id]=true } }
    // A structured node owns every node and scope nested inside its bodies.
    for n in originals { for id in selected { owner:=node_by_id(g,id); if owner==nil { continue }
        for s in scopes { if s.owner==owner.id && within_scope(g,n.scope,s.id) { chosen[n.id]=true; break } }
    } }
    for n in originals { if chosen[n.id] { remap[n.id]=new_id(p); for s in n.inputs { remap[s.id]=new_id(p) }; for s in n.outputs { remap[s.id]=new_id(p) }; for s in n.archived_operator_inputs { remap[s.id]=new_id(p) } } }
    for s in scopes { if chosen[s.owner] { remap[s.id]=new_id(p) } }
    for s in scopes { if remap[s.id]==0 { continue }; item:=s; item.id=remap[s.id]; item.owner=remap[s.owner]; item.entry=remap[s.entry]
        if remap[s.parent]!=0 { item.parent=remap[s.parent] }; append(&g.scopes,item)
    }
    for n in originals { if !chosen[n.id] { continue }; item:=n; item.id=remap[n.id]; item.layout_origin=nil; if remap[n.scope]!=0 { item.scope=remap[n.scope] } else { item.position+=Vec2{40,40}; append(&result,item.id) }
        item.body_scope=remap[n.body_scope]; item.else_scope=remap[n.else_scope]
        item.when_condition_scope=remap[n.when_condition_scope]
        item.join_node=remap[n.join_node]
        if n.assignment_group!=0 { if remap[n.assignment_group]==0 { remap[n.assignment_group]=new_id(p) }; item.assignment_group=remap[n.assignment_group] }
        item.branch_arms=make([dynamic]Branch_Arm)
        for original in n.branch_arms { arm:=original; arm.scope=remap[arm.scope]; arm.condition_scope=remap[arm.condition_scope]; arm.output_socket=remap[arm.output_socket]; arm.condition_socket=remap[arm.condition_socket]; append(&item.branch_arms,arm) }
        if (item.kind==.Read || item.kind==.Assign) && remap[n.callee_id]!=0 { item.callee_id=remap[n.callee_id] }
        item.inputs=make([dynamic]Socket); item.outputs=make([dynamic]Socket)
        item.archived_operator_inputs=make([dynamic]Socket); item.operator_hidden_links=make([dynamic]Link)
        for original in n.inputs { s:=original; s.id=remap[s.id]; append(&item.inputs,s) }; for original in n.outputs { s:=original; s.id=remap[s.id]; append(&item.outputs,s) }
        for original in n.archived_operator_inputs { s:=original; s.id=remap[s.id]; append(&item.archived_operator_inputs,s) }
        for original in n.operator_hidden_links {
            l:=original; if remap[l.to_node]==0 { continue }; if remap[l.from_node]!=0 { l.from_node=remap[l.from_node]; l.from_socket=remap[l.from_socket] }
            l.id=new_id(p); l.to_node=remap[l.to_node]; l.to_socket=remap[l.to_socket]; append(&item.operator_hidden_links,l)
        }; append(&g.nodes,item)
    }
    for original in links { if remap[original.to_node]==0 { continue }; l:=original
        if remap[l.from_node]==0 { n:=node_by_id(g,l.from_node); s:=socket_by_id(n,l.from_socket,true); if s==nil || s.kind==.Execution { continue } } else { l.from_node=remap[l.from_node]; l.from_socket=remap[l.from_socket] }
        l.id=new_id(p); l.to_node=remap[l.to_node]; l.to_socket=remap[l.to_socket]; append(&g.links,l)
    }; return result
}
