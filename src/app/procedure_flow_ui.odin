package main

import "core:fmt"
import "core:strings"
import e "../engine"
import ui "../ui"

frame_procedure_flow :: proc(a:^Editor,focus:e.Id=0) {
    g:=current_graph(a); if g==nil { return }
    scope:=e.scope_by_id(g,current_scope(a,g)); if scope==nil { frame_graph(a,false); return }
    node:=e.node_by_id(g,focus); if node==nil { id:=scope.entry; if e.hidden_scope_entry(g,e.node_by_id(g,id)) { id=e.scope_exec_start(g,scope.id) }; node=e.node_by_id(g,id) }
    if node!=nil { owner:=e.folded_store_owner(g,node.id); if owner!=0 { node=e.node_by_id(g,owner) } }
    if node==nil { frame_graph(a,false); return }
    g.zoom=0.8
    width:=e.flow_node_width(g,node)
    height:=node_rect(a,g,node).height/g.zoom
    g.pan=-node.position-e.Vec2{width/2,height/2}
    // Put the entry near the left side so its first consumers remain in view.
    if focus==0 { g.pan[0]=(32-a.canvas.width/2)/canvas_scale(a,g).x-node.position[0] }
}

arrange_procedure_flow :: proc(a:^Editor) {
    g:=current_graph(a); if g==nil || relation_view(a) { return }
    width:=e.flow_layout_width(g)
    if !g.read_only { checkpoint(a) }
    layout_procedure_scope(g,current_scope(a,g),width)
    frame_procedure_flow(a); a.dirty=true
    a.status="Arranged this scope from inputs on the left to outputs on the right."
}

layout_procedure_scope :: proc(g:^e.Graph,scope_id:e.Id,width:f32) {
    if !g.read_only { remember_node_positions(g) }
    scope:=e.scope_by_id(g,scope_id); if scope==nil { return }
    entry:=e.node_by_id(g,scope.entry); if e.hidden_scope_entry(g,entry) { entry=e.node_by_id(g,e.scope_exec_start(g,scope_id)) }; if entry==nil { return }
    anchor:=entry.position
    owner:=e.node_by_id(g,scope.owner)
    inline:=e.branch_arm_for_scope(owner,scope_id)>=0
    e.layout_scope_left_to_right(g,scope_id,width)
    if inline { e.flow_scope_translate(g,scope_id,anchor-entry.position) }
}

restore_parent_scope :: proc(a:^Editor,g:^e.Graph,previous:Nav_Location) {
    a.scope=previous.scope; a.selected=previous.selected; clear(&a.selection)
    for id in previous.selection { if e.node_by_id(g,id)!=nil { a.selection[id]=true } }
    if a.selected!=0 && e.node_by_id(g,a.selected)!=nil { a.selection[a.selected]=true } else { a.selected=0 }
    g.pan=previous.pan; g.zoom=previous.zoom
    // The caller's arrangement stays exact; keep any child-scope adjustments
    // so entering that scope again uses the user's latest arrangement.
    for saved in previous.nodes { if node:=e.node_by_id(g,saved.id); node!=nil && node.scope==previous.scope {
        node.position=saved.position; node.collapsed=saved.collapsed; node.stores_expanded=saved.stores_expanded
    } }
    a.entry_key=previous.entry_key; a.catalog_selected_index=previous.catalog_selected_index
    a.source_location={}; a.inspect_id=0; a.source_scroll=0; a.source_tab=0
    a.status="Returned to the parent scope; its selection and view are restored."
}

focus_flow_node :: proc(a:^Editor,id:e.Id) {
    g:=current_graph(a); if g==nil { return }; node:=e.node_by_id(g,id); if node==nil { return }
    a.scope=node.scope; a.selected=id; clear(&a.selection); a.selection[id]=true
    a.inspect_id=0; a.source_location={}; frame_procedure_flow(a,id)
}

Flow_Variable :: struct { node:e.Id, name,type_name:string }
flow_scope_within :: proc(g:^e.Graph,scope,parent:e.Id) -> bool {
    if parent==0 { return false }
    scope:=scope
    for scope!=0 { if scope==parent { return true }; current:=e.scope_by_id(g,scope); if current==nil { break }; scope=current.parent }
    return false
}
flow_variables :: proc(g:^e.Graph,scope:e.Id) -> [dynamic]Flow_Variable {
    variables:[dynamic]Flow_Variable; variables.allocator=context.temp_allocator
    names:=make(map[string]bool,context.temp_allocator); current:=scope; constants_only:=false
    for current!=0 {
        for &node in g.nodes {
            if node.scope!=current { continue }
            if node.kind==.When {
                if flow_scope_within(g,scope,node.body_scope) || flow_scope_within(g,scope,node.else_scope) || flow_scope_within(g,scope,node.when_condition_scope) { continue }
                for decl in node.when_declarations {
                    if names[decl.name] { continue }
                    if constants_only { source:=e.node_by_id(g,decl.id); if source==nil || source.operation!="::" { continue } }
                    names[decl.name]=true; append(&variables,Flow_Variable{decl.id,decl.name,decl.type_name})
                }
                continue
            }
            if constants_only && !(node.kind==.Variable && node.operation=="::") { continue }
            if e.is_variable_declaration(&node) {
                if node.name=="_" || names[node.name] { continue }
                names[node.name]=true; append(&variables,Flow_Variable{node.id,node.name,node.type_name})
            } else if node.kind==.Entry || node.kind==.Range && flow_scope_within(g,scope,node.body_scope) {
                for socket in node.outputs { if socket.kind==.Value && !names[socket.name] {
                    names[socket.name]=true; append(&variables,Flow_Variable{node.id,socket.name,socket.type_name})
                } }
            }
        }
        parent:=e.scope_by_id(g,current); if parent==nil { break }
        if g.read_only && !constants_only {
            results:=parent.named_results[:]
            if current==g.root_scope { results=g.results[:] }
            for result in results {
                if current==g.root_scope && e.body_unnamed_result(result.name) || result.name=="_" || names[result.name] { continue }
                names[result.name]=true
                append(&variables,Flow_Variable{parent.entry,result.name,result.type_name})
            }
            owner:=e.node_by_id(g,parent.owner)
            if owner!=nil && owner.kind==.ProcedureLiteral { constants_only=true }
        }
        current=parent.parent
    }
    return variables
}

next_variable_use :: proc(a:^Editor,binding:e.Id,name:string) {
    g:=current_graph(a); if g==nil { return }
    direct:=make(map[e.Id]bool,context.temp_allocator); defer delete(direct)
    source:=e.node_by_id(g,binding)
    // Collect named Inputs/Store consumers once so navigation stays linear
    // when a long procedure has many nodes and wires.
    for link in g.links {
        if link.broken || link.from_node!=binding { continue }
        output:=e.socket_by_id(source,link.from_socket,true)
        if output!=nil && output.kind==.Value && output.name==name { direct[link.to_node]=true }
    }
    first,next:e.Id; after:=false
    for node in g.nodes {
        if node.id==a.selected { after=true; continue }
        use:=direct[node.id] || node.kind==.Read && node.callee_id==binding && node.name==name
        // Nearby parameter uses can connect straight from Inputs. Navigation
        // follows that named value socket as well as a distant local Read.
        if !use { continue }
        if first==0 { first=node.id }; if after { next=node.id; break }
    }
    if next==0 { next=first }
    if next!=0 { focus_flow_node(a,next) } else { set_status(a,"No projected uses of %s.",name) }
}

variable_usage_controls :: proc(a:^Editor,node:^e.Node) {
    ctx:=&a.ui
    if node.kind==.Entry {
        for socket in node.outputs { if socket.kind==.Value {
            row(ctx); if button(ctx,fmt.tprintf("Next use of %s",socket.name)) { next_variable_use(a,node.id,socket.name); return }
        } }
        return
    }
    if node.kind!=.Read && !e.is_variable_declaration(node) { return }
    if node.kind==.Read && node.callee_id!=0 {
        row(ctx); if button(ctx,"Go to stored variable") { focus_flow_node(a,node.callee_id); return }
    }
    binding:=node.id; if node.kind==.Read { binding=node.callee_id }
    if binding!=0 { row(ctx); if button(ctx,"Next use of variable") { next_variable_use(a,binding,node.name); return } }
    row(ctx); if button(ctx,"Choose variable...") { a.popup=.Variables }
}

variable_browser_ui :: proc(a:^Editor) {
    g:=current_graph(a); ctx:=&a.ui
    if g==nil { row(ctx); ui.label(ctx,"Open a procedure first."); return }
    node:=e.node_by_id(g,a.selected); choosing:=!g.read_only && node!=nil && (node.kind==.Read || node.kind==.Assign)
    row(ctx,60)
    if choosing { ui.text(ctx,"Choose the variable this node reads or updates. The selected variable supplies its name and type.") }
    else { ui.text(ctx,"Choose a variable or parameter to inspect. Nearby parameters use Inputs wires; distant uses have local Reads.") }
    variables:=flow_variables(g,current_scope(a,g))
    if len(variables)==0 { row(ctx); ui.label(ctx,"No variables or parameters in this scope.") }
    for variable in variables {
        ui_id(ctx,variable.node); ui_id(ctx,variable.name); row(ctx)
        clicked:=button(ctx,fmt.tprintf("%s: %s",variable.name,variable.type_name))
        ui.pop_id(ctx); ui.pop_id(ctx)
        if !clicked { continue }
        if choosing {
            checkpoint(a); node.name=strings.clone(variable.name); node.type_name=strings.clone(variable.type_name); node.callee_id=variable.node
            for &socket in node.inputs { if socket.kind==.Value { socket.type_name=node.type_name } }
            for &socket in node.outputs { if socket.kind==.Value {
                socket.type_name=node.type_name
                if node.kind==.Read { socket.type_name=e.read_output_type(node); socket.name="value"; if node.read_address { socket.name="address" } }
            } }
            for &link in g.links { if link.from_node==node.id || link.to_node==node.id {
                from:=e.socket_by_id(e.node_by_id(g,link.from_node),link.from_socket,true); to:=e.socket_by_id(e.node_by_id(g,link.to_node),link.to_socket,false)
                link.broken=from==nil || to==nil; if !link.broken { link.broken=!e.compatible(from.type_name,to.type_name) }
            } }
            if node.kind==.Read { e.sync_read_output(g,node) }
            a.inspect_id=0; a.node_name_edit={}
        } else { focus_flow_node(a,variable.node) }
        close_popup(a); return
    }
}
