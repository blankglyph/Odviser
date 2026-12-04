package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import e "../engine"
import gfx "../desktop"
import ui "../ui"

Branch_Smoke_State :: struct {
    graph,branch,first_condition,first_output,then_output,second_condition,second_output,second_scope,source_branch:e.Id,
    first_position:e.Vec2,
    source_pan:e.Vec2,
    source_entry_position:e.Vec2,
    source_zoom:f32,
    source_frame:int,
    started,done:bool,
}
branch_smoke_state:Branch_Smoke_State

branch_smoke_hover_sidebar_text :: proc(a:^Editor,label:string,ordinal:=0) {
    panel:=branch_sidebar_content_rect(a); occurrence:=0
    for command in a.ui.commands {
        text,ok:=command.variant.(ui.Command_Text); if !ok || text.str!=label { continue }
        p:=gfx.Vector2{f32(text.pos[0])+8,f32(text.pos[1])+8}; if !gfx.contains(p,panel) { continue }
        if occurrence==ordinal { smoke_mouse(p); return }; occurrence+=1
    }
    smoke_expect(false,fmt.tprintf("Branch sidebar control is visible: %s (%d)",label,ordinal))
}
branch_smoke_hover_graph :: proc(a:^Editor) { smoke_mouse({a.canvas.x+20,a.canvas.y+a.canvas.height-20}) }
branch_smoke_report :: proc(a:^Editor,g:^e.Graph,scope:e.Id,value:string) -> e.Id {
    id:=e.create_call(&a.project,g,scope,{},0,"branch_report",[]e.Parameter{{name="value",type_name="i32"}},nil)
    for socket in e.node_by_id(g,id).inputs { if socket.kind==.Value { smoke_expect(e.set_input_default(g,id,socket.id,value)=="","Branch report has a valid input value") } }
    smoke_expect(e.connect_exec(&a.project,g,e.scope_by_id(g,scope).entry,id)=="","Branch body contains an ordered report call")
    return id
}
branch_smoke_expect_separate_cards :: proc(a:^Editor,g:^e.Graph) {
    for &left,index in g.nodes {
        if left.kind==.Frame || !canvas_node_visible(a,g,&left) { continue }
        for &right,other_index in g.nodes {
            if other_index<=index || right.kind==.Frame || !canvas_node_visible(a,g,&right) { continue }
            smoke_expect(!gfx.overlaps(node_rect(a,g,&left),node_rect(a,g,&right)),fmt.tprintf("Visible branch cards have separate lanes: %s / %s",left.name,right.name))
        }
    }
}
branch_smoke_expect_routes :: proc(a:^Editor) {
    g:=current_graph(a); n:=e.node_by_id(g,branch_smoke_state.branch)
    smoke_expect(n!=nil && n.kind==.Branch && n.name=="If / Else","Branch has a standardized name and kind")
    for arm,index in n.branch_arms {
        scope:=e.scope_by_id(g,arm.scope); smoke_expect(scope!=nil,"Every branch retains its owned tree")
        route:=false
        for link in g.links { if !link.broken && link.from_node==n.id && link.from_socket==arm.output_socket && link.to_node==e.branch_arm_start(g,n,index) { route=true } }
        smoke_expect(route && canvas_scope_visible(a,g,arm.scope),"Each branch output is directly wired to its first statement or continuation")
        smoke_expect(!canvas_node_visible(a,g,e.node_by_id(g,scope.entry)),"Branch scope entry sentinels have no visible cards")
    }
    smoke_expect(n.branch_arms[0].condition_socket==branch_smoke_state.first_condition && n.branch_arms[0].output_socket==branch_smoke_state.first_output,"Customization preserves original condition and True output sockets")
    for socket in n.outputs { smoke_expect(socket.name!="then","Branch exposes only its arm routes; the continuation is reached by branch tails") }
    branch_smoke_expect_separate_cards(a,g)
}
branch_smoke_reopen :: proc(a:^Editor) {
    root:=strings.clone(a.root); other:=e.join_path(root,"other-project"); _=os.make_directory_all(other); blank:=e.new_project()
    smoke_expect(e.save_project(other,&blank)=="","Reopen fixture stays in Odviser")
    smoke_expect(open_project_directory(a,other),"Switch away from saved branch project")
    smoke_expect(open_project_directory(a,root),"Saved branch project reopens")
    open_graph(a,branch_smoke_state.graph); a.selected=branch_smoke_state.branch; clear(&a.selection); a.selection[a.selected]=true; graph_sidebar_set_open(a,true); frame_procedure_flow(a)
}
branch_smoke_source :: proc(a:^Editor) {
    root:=e.join_path(a.root,"source-fixture"); _=os.make_directory_all(root)
    code:="package branch_source\nprobe :: proc(value:i32)->bool { return value>0 }\nreport :: proc(value:i32) {}\nmain :: proc() { if probe(1) { report(1) } else if ready:=probe(2); ready { report(2) } else { report(3) } }\n"
    smoke_expect(os.write_entire_file(e.join_path(root,"main.odin"),code)==nil,"Source branch fixture stays local")
    e.destroy_job(a.index_job); a.index_job=nil; a.catalog=new(e.Catalog); a.catalog^=e.build_catalog(root,&a.project.config)
    entry:^e.Catalog_Entry; for &item in a.catalog.entries { if item.kind==.Procedure && item.name=="main" { entry=&item; break } }
    smoke_expect(entry!=nil,"Local source procedure is indexed"); open_body(a,entry)
    g:=current_graph(a); for n in g.nodes { if n.kind==.Branch { branch_smoke_state.source_branch=n.id; break } }
    a.selected=branch_smoke_state.source_branch; clear(&a.selection); a.selection[a.selected]=true; graph_sidebar_set_open(a,true); frame_procedure_flow(a)
}

branch_smoke_input :: proc(a:^Editor,frame:int) {
    s:=&branch_smoke_state; if s.done { return }; if frame>0 { smoke_mouse(smoke_pointer) }; g:=current_graph(a)
    switch frame {
    case 0:
        a.project=e.new_project(); s.graph=e.create_graph(&a.project,"main",".","main"); open_graph(a,s.graph); g=current_graph(a)
        s.branch=e.create_node(&a.project,g,.Branch,g.root_scope,{})
        n:=e.node_by_id(g,s.branch); s.first_condition=n.branch_arms[0].condition_socket; s.first_output=n.branch_arms[0].output_socket
        smoke_expect(e.set_input_default(g,s.branch,s.first_condition,"false")=="","If condition starts with an editable bool value")
        body,other:=n.body_scope,n.else_scope; _=branch_smoke_report(a,g,body,"1"); _=branch_smoke_report(a,g,other,"4")
        continuation:=e.create_call(&a.project,g,g.root_scope,{},0,"branch_report",[]e.Parameter{{name="value",type_name="i32"}},nil)
        for socket in e.node_by_id(g,continuation).inputs { if socket.kind==.Value { smoke_expect(e.set_input_default(g,continuation,socket.id,"99")=="","Continuation report input is valid") } }
        smoke_expect(e.connect_exec(&a.project,g,e.scope_by_id(g,g.root_scope).entry,s.branch)=="","Procedure enters standardized Branch")
        smoke_expect(e.connect_exec(&a.project,g,s.branch,continuation)=="","Every branch tail connects directly to the shared continuation")
        smoke_expect(os.write_entire_file(e.join_path(a.root,"helpers.odin"),"package main\nimport \"core:fmt\"\nbranch_report :: proc(value:i32) { fmt.printf(\"native-branch-result: %d\\n\",value) }\n")==nil,"Native branch compiler helper is local")
        a.selected=s.branch; clear(&a.selection); a.selection[s.branch]=true; g.pan={}; g.zoom=.8; e.layout_scope_left_to_right(g,g.root_scope,e.flow_layout_width(g)); frame_procedure_flow(a); a.framed=true
    case 1,2: branch_smoke_hover_graph(a)
    case 3: smoke_key(.N,true)
    case 4: smoke_key(.N,false)
    case 6,7: branch_smoke_hover_sidebar_text(a,"Add else if")
    case 8: smoke_button(.LEFT,true)
    case 9: smoke_button(.LEFT,false)
    case 11,12: branch_smoke_hover_sidebar_text(a,"Add else if")
    case 13: smoke_button(.LEFT,true)
    case 14: smoke_button(.LEFT,false)
    case 16:
        n:=e.node_by_id(g,s.branch); s.second_condition=n.branch_arms[2].condition_socket; s.second_output=n.branch_arms[2].output_socket; s.second_scope=n.branch_arms[2].scope
    case 17,18: branch_smoke_hover_sidebar_text(a,"Remove else if 1")
    case 19: smoke_button(.LEFT,true)
    case 20: smoke_button(.LEFT,false)
    case 22,23: branch_smoke_hover_sidebar_text(a,"false",1)
    case 24: smoke_button(.LEFT,true)
    case 25: smoke_button(.LEFT,false)
    case 26: smoke_key(.LCTRL,true); smoke_key(.A,true)
    case 27: smoke_key(.LCTRL,false); smoke_key(.A,false); smoke_text(a,"true")
    case 28: smoke_key(.RETURN,true)
    case 29: smoke_key(.RETURN,false)
    case 31:
        n:=e.node_by_id(g,s.branch); s.first_position=n.position
    case 32,33: branch_smoke_hover_graph(a)
    case 34: smoke_button(.LEFT,true)
    case 35: smoke_button(.LEFT,false)
    case 36: smoke_key(.LCTRL,true); smoke_key(.Z,true)
    case 37: smoke_key(.LCTRL,false); smoke_key(.Z,false)
    case 39: smoke_key(.LCTRL,true); smoke_key(.Z,true)
    case 40: smoke_key(.LCTRL,false); smoke_key(.Z,false)
    case 42: smoke_key(.LCTRL,true); smoke_key(.Y,true)
    case 43: smoke_key(.LCTRL,false); smoke_key(.Y,false)
    case 45: smoke_key(.LCTRL,true); smoke_key(.Y,true)
    case 46: smoke_key(.LCTRL,false); smoke_key(.Y,false)
    case 48:
        a.selected=s.branch; clear(&a.selection); a.selection[s.branch]=true
        _=branch_smoke_report(a,g,s.second_scope,"3"); e.layout_scope_left_to_right(g,g.root_scope,e.flow_layout_width(g)); frame_procedure_flow(a)
    case 50,51: branch_smoke_hover_sidebar_text(a,"Remove else if 1")
    case 52: smoke_button(.LEFT,true)
    case 53: smoke_button(.LEFT,false)
    case 55,56: smoke_hover_menu_command(a,.File,"Save")
    case 57: smoke_button(.LEFT,true)
    case 58: smoke_button(.LEFT,false)
    case 61: branch_smoke_reopen(a)
    case 64,65: branch_smoke_hover_sidebar_text(a,"Enter Else If 1 tree")
    case 66: smoke_button(.LEFT,true)
    case 67: smoke_button(.LEFT,false)
    case 69,70: smoke_hover_graph_header(a,"Parent")
    case 71: smoke_button(.LEFT,true)
    case 72: smoke_button(.LEFT,false)
    case 74:
        a.selected=s.branch; clear(&a.selection); a.selection[s.branch]=true; start_compiler(a,.Build,true); s.started=true
    }
    if frame>80 && s.started && a.process_job!=nil && a.process_reported && e.job_done(a.process_job) && s.source_branch==0 { branch_smoke_source(a); s.source_frame=frame }
    if s.source_branch!=0 {
        step:=frame-s.source_frame
        if step==2 || step==3 { branch_smoke_hover_sidebar_text(a,"Add else if") }
        if step==4 { smoke_button(.LEFT,true) }
        if step==5 { smoke_button(.LEFT,false) }
        if step==7 || step==8 { smoke_hover_graph_header(a,"Fit all") }
        if step==9 { smoke_button(.LEFT,true) }
        if step==10 { smoke_button(.LEFT,false) }
        if step==11 { s.source_pan=g.pan; s.source_zoom=g.zoom }
        if step==12 || step==13 { branch_smoke_hover_sidebar_text(a,"Enter Else If 1 tree") }
        if step==14 { smoke_button(.LEFT,true) }
        if step==15 { smoke_button(.LEFT,false) }
        if step==16 { source:=e.node_by_id(g,s.source_branch); smoke_expect(current_scope(a,g)==source.branch_arms[1].scope,"Source sidebar opens the elseif tree"); s.source_entry_position=e.node_by_id(g,e.scope_exec_start(g,current_scope(a,g))).position }
        if step==17 || step==18 { smoke_hover_graph_header(a,"Arrange L-R") }
        if step==19 { smoke_button(.LEFT,true) }
        if step==20 { smoke_button(.LEFT,false) }
        if step==21 { smoke_expect(e.node_by_id(g,e.scope_exec_start(g,current_scope(a,g))).position==s.source_entry_position,"Arranging an entered branch preserves its first statement anchor") }
        if step==22 || step==23 { smoke_hover_graph_header(a,"Back") }
        if step==24 { smoke_button(.LEFT,true) }
        if step==25 { smoke_button(.LEFT,false) }
        if step==26 { smoke_expect(current_scope(a,g)==g.root_scope && a.selected==s.source_branch && g.pan==s.source_pan && g.zoom==s.source_zoom,"One Back restores the source branch, selection, and camera across a lazy condition scope"); branch_smoke_expect_separate_cards(a,g) }
        if step==27 || step==28 { branch_smoke_hover_graph(a) }
        if step==29 { smoke_key(.LSHIFT,true); smoke_key(.TAB,true) }
        if step==30 { smoke_key(.LSHIFT,false); smoke_key(.TAB,false) }
        if step==31 { source:=e.node_by_id(g,s.source_branch); smoke_expect(current_scope(a,g)==source.else_scope,"Shift+Tab enters the source Else tree") }
        if step==32 || step==33 { smoke_hover_graph_header(a,"Back") }
        if step==34 { smoke_button(.LEFT,true) }
        if step==35 { smoke_button(.LEFT,false) }
        if step==36 { smoke_expect(current_scope(a,g)==g.root_scope && a.selected==s.source_branch && g.pan==s.source_pan && g.zoom==s.source_zoom,"One Back restores the source branch from Else despite its lexical condition parent"); branch_smoke_expect_separate_cards(a,g) }
    }
}

branch_smoke_verify :: proc(a:^Editor,frame:int) -> bool {
    s:=&branch_smoke_state; g:=current_graph(a); if g==nil { return false }; n:=e.node_by_id(g,s.branch)
    switch frame {
    case 5: smoke_expect(a.graph_sidebar_open,"N opens Branch customization beside Inspector"); branch_smoke_expect_routes(a)
    case 10:
        smoke_expect(len(n.branch_arms)==3,"Native Add else if creates a bool condition and an exec branch")
        arm:=n.branch_arms[1]; a.pending_node=n.id; a.pending_socket=arm.output_socket; a.pending_output=true
        smoke_expect(pending_add_scope(a,g)==arm.scope,"Dragging an arm output into Add creates the node inside that arm's lexical scope")
        a.pending_node=0; a.pending_socket=0; a.pending_output=false
        fixture:=e.new_project(); fixture_graph:=e.create_graph(&fixture,"bypass",".","main"); bypass:=e.graph_by_id(&fixture,fixture_graph)
        branch:=e.create_node(&fixture,bypass,.Branch,bypass.root_scope,{})
        smoke_expect(e.set_branch_else(&fixture,bypass,branch,false)=="","False insertion fixture has no explicit Else scope")
        selector:=e.node_by_id(bypass,branch); false_arm:=selector.branch_arms[len(selector.branch_arms)-1]
        a.pending_node=branch; a.pending_socket=false_arm.output_socket; a.pending_output=true
        smoke_expect(false_arm.scope==0 && pending_add_scope(a,bypass)==selector.scope,"Dragging an unscoped False output creates the shared continuation in the Branch's enclosing scope")
        continuation:=e.create_node(&fixture,bypass,.Variable,pending_add_scope(a,bypass),{},"i32")
        input:e.Id; for socket in e.node_by_id(bypass,continuation).inputs { if socket.kind==.Execution { input=socket.id; break } }
        smoke_expect(e.connect(&fixture,bypass,branch,false_arm.output_socket,continuation,input)=="" && e.node_by_id(bypass,continuation).scope==bypass.root_scope && e.node_by_id(bypass,branch).join_node==continuation,"Connecting False to its new Store keeps a valid enclosing scope and the no-Else shared continuation")
        a.pending_node=0; a.pending_socket=0; a.pending_output=false
    case 15: smoke_expect(len(n.branch_arms)==4,"Native Add else if creates multiple clauses")
    case 21:
        smoke_expect(len(n.branch_arms)==3 && n.branch_arms[1].condition_socket==s.second_condition && n.branch_arms[1].output_socket==s.second_output && n.branch_arms[1].scope==s.second_scope,"Removing one empty clause preserves and renumbers its sibling's sockets and tree")
        branch_smoke_expect_routes(a)
    case 30:
        socket:=e.socket_by_id(n,s.second_condition,false); smoke_expect(socket!=nil && socket.default_value=="true" && socket.has_default,"Native sidebar condition field edits the bool input")
        smoke_expect(!a.moving && !a.grab && !a.box_select && a.wire_node==0,"Sidebar field typing does not drag nodes or start graph gestures")
    case 38: smoke_expect(e.socket_by_id(n,s.second_condition,false).default_value=="false","Undo restores an edited condition")
    case 41: smoke_expect(len(n.branch_arms)==4,"Undo restores the removed execution branch")
    case 44: smoke_expect(len(n.branch_arms)==3 && n.branch_arms[1].condition_socket==s.second_condition,"Redo removes the same empty branch")
    case 47: smoke_expect(e.socket_by_id(n,s.second_condition,false).default_value=="true","Redo restores condition editing")
    case 54:
        smoke_expect(len(n.branch_arms)==3 && strings.contains(a.status,"Remove the nodes"),"Removing a populated branch is rejected and preserves its node tree")
        branch_smoke_expect_routes(a)
    case 59: smoke_expect(!a.dirty,"Native Save persists branch customization")
    case 62:
        smoke_expect(len(n.branch_arms)==3 && n.branch_arms[1].condition_socket==s.second_condition && e.socket_by_id(n,s.second_condition,false).default_value=="true","Save/reopen retains clause structure and condition defaults")
        branch_smoke_expect_routes(a); smoke_expect(capture_editor(a,e.join_path(e.metadata_dir(a.root),"branch-customization.png")),"Authored branch screenshot saved")
    case 68: smoke_expect(current_scope(a,g)==s.second_scope,"Native Enter tree opens the selected elseif scope")
    case 73: smoke_expect(current_scope(a,g)==g.root_scope,"Back returns to the enclosing visible branch trees")
    }
    if s.source_branch!=0 && frame>=s.source_frame+37 {
        sync.mutex_lock(&a.process_job.mutex); output:=strings.clone(strings.to_string(a.process_job.output)); sync.mutex_unlock(&a.process_job.mutex)
        if a.process_job.exit_code!=0 { fmt.eprintln(output) }
        smoke_expect(a.process_job.exit_code==0 && strings.contains(output,"native-branch-result: 3\nnative-branch-result: 99"),"The selected elseif tree executes before the shared continuation")
        source:=e.node_by_id(g,s.source_branch); smoke_expect(g.read_only && source!=nil && source.kind==.Branch && len(source.branch_arms)==3,"Parsed source if/elseif/else uses one read-only standardized Branch")
        smoke_expect(a.selected==s.source_branch && len(source.branch_arms)==3,"Disabled source Add else if does not mutate projection or selection")
        for arm in source.branch_arms { smoke_expect(canvas_scope_visible(a,g,arm.scope),"Source branch bodies appear as visible node trees") }
        smoke_expect(capture_editor(a,e.join_path(e.metadata_dir(a.root),"source-branches.png")),"Source branch screenshot saved")
        s.done=true; fmt.println("Branch smoke passed: direct arm paths and shared continuation, False bypass insertion, N sidebar, native add/remove elseif clauses, typed conditions, stable socket IDs, undo/redo, nonempty removal guard, save/reopen, branch navigation, selected-arm runtime, read-only source branches."); return true
    }
    return false
}
