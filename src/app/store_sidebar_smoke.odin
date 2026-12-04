package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import e "../engine"
import gfx "../desktop"
import ui "../ui"

Store_Sidebar_Smoke :: struct {
    graph,first,second,initial_socket,swap_first,swap_second,source_first:e.Id,
    source_frame:int,
    started,done:bool,
}
store_sidebar_smoke_state:Store_Sidebar_Smoke

store_smoke_select :: proc(a:^Editor,id:e.Id) {
    a.selected=id; clear(&a.selection); a.selection[id]=true; a.inspect_id=0
}
store_smoke_hover_text :: proc(a:^Editor,label:string,ordinal:=0) {
    panel:=store_sidebar_content_rect(a); occurrence:=0
    for command in a.ui.commands {
        text,ok:=command.variant.(ui.Command_Text); if !ok || text.str!=label { continue }
        p:=gfx.Vector2{f32(text.pos[0])+8,f32(text.pos[1])+8}; if !gfx.contains(p,panel) { continue }
        if occurrence==ordinal { smoke_mouse(p); return }; occurrence+=1
    }
    smoke_expect(false,fmt.tprintf("Store sidebar control is visible: %s (%d)",label,ordinal))
}
store_smoke_first_input :: proc(g:^e.Graph,id:e.Id) -> ^e.Socket {
    n:=e.node_by_id(g,id); for &socket in n.inputs { if socket.kind==.Value { return &socket } }; return nil
}
store_smoke_read :: proc(a:^Editor,g:^e.Graph,name:string) -> e.Id {
    id:=e.create_node(&a.project,g,.Read,g.root_scope,{},"i32")
    smoke_expect(e.record_variable_name(g,id,name)=="","Runtime fixture reads declared storage")
    return id
}
store_smoke_reopen :: proc(a:^Editor) {
    s:=&store_sidebar_smoke_state; root:=strings.clone(a.root); other:=e.join_path(root,"other-project"); blank:=e.new_project()
    smoke_expect(e.save_project(other,&blank)=="","Store reopen fixture stays local")
    smoke_expect(open_project_directory(a,other),"Switch away from saved Store rows")
    smoke_expect(open_project_directory(a,root),"Store project reopens")
    open_graph(a,s.graph); store_smoke_select(a,s.swap_first); graph_sidebar_set_open(a,true); frame_procedure_flow(a)
}
store_smoke_source :: proc(a:^Editor,frame:int) {
    s:=&store_sidebar_smoke_state; root:=e.join_path(a.root,"source-fixture"); _=os.make_directory_all(root)
    source:="package store_source\nmain :: proc() { left, right: i32 = 1, 2; _ = left; _ = right }\n"
    smoke_expect(os.write_entire_file(e.join_path(root,"main.odin"),source)==nil,"Read-only Store source fixture stays local")
    e.destroy_job(a.index_job); a.index_job=nil; a.catalog=new(e.Catalog); a.catalog^=e.build_catalog(root,&a.project.config)
    entry:^e.Catalog_Entry; for &item in a.catalog.entries { if item.kind==.Procedure && item.name=="main" { entry=&item; break } }
    smoke_expect(entry!=nil,"Read-only Store procedure is indexed"); open_body(a,entry)
    g:=current_graph(a); for n in g.nodes { if n.kind==.Variable && n.name=="left" { s.source_first=n.id; break } }
    smoke_expect(s.source_first!=0,"Typed source tuple projects Store rows")
    store_smoke_select(a,s.source_first); graph_sidebar_set_open(a,true); frame_procedure_flow(a); s.source_frame=frame
}

store_sidebar_smoke_input :: proc(a:^Editor,frame:int) {
    s:=&store_sidebar_smoke_state; if s.done { return }; if frame>0 { smoke_mouse(smoke_pointer) }; g:=current_graph(a)
    switch frame {
    case 0:
        a.project=e.new_project(); s.graph=e.create_graph(&a.project,"main",".","main"); open_graph(a,s.graph); g=current_graph(a)
        s.first=e.create_node(&a.project,g,.Variable,g.root_scope,{},"i32")
        smoke_expect(e.record_variable_name(g,s.first,"left")=="","Store fixture has a variable name")
        socket:=store_smoke_first_input(g,s.first); s.initial_socket=socket.id
        smoke_expect(e.set_input_default(g,s.first,socket.id,"7")=="","Store fixture has an inline value")
        smoke_expect(e.connect_exec(&a.project,g,e.scope_by_id(g,g.root_scope).entry,s.first)=="","Store fixture participates in execution")
        helper:="package main\nimport \"core:fmt\"\nstore_report :: proc(left,right:i32) { fmt.printf(\"native-store-result: %d %d\\n\",left,right) }\n"
        smoke_expect(os.write_entire_file(e.join_path(a.root,"helpers.odin"),helper)==nil,"Store helper stays local")
        store_smoke_select(a,s.first); graph_sidebar_set_open(a,true); frame_procedure_flow(a)
    case 2,3: store_smoke_hover_text(a,":= Infer type")
    case 4: smoke_button(.LEFT,true)
    case 5: smoke_button(.LEFT,false)
    case 7,8: store_smoke_hover_text(a,": Type + value")
    case 9: smoke_button(.LEFT,true)
    case 10: smoke_button(.LEFT,false)
    case 12,13: store_smoke_hover_text(a,": Type (zero)")
    case 14: smoke_button(.LEFT,true)
    case 15: smoke_button(.LEFT,false)
    case 17,18: store_smoke_hover_text(a,":= Infer type")
    case 19: smoke_button(.LEFT,true)
    case 20: smoke_button(.LEFT,false)
    case 22,23: store_smoke_hover_text(a,"Add assignment row")
    case 24: smoke_button(.LEFT,true)
    case 25: smoke_button(.LEFT,false)
    case 27,28: store_smoke_hover_text(a,"Remove row 2")
    case 29: smoke_button(.LEFT,true)
    case 30: smoke_button(.LEFT,false)
    case 32,33,75,76: smoke_mouse({a.canvas.x+20,a.canvas.y+a.canvas.height-20})
    case 34,77: smoke_button(.LEFT,true)
    case 35,78: smoke_button(.LEFT,false)
    case 36,44,79: smoke_key(.LCTRL,true); smoke_key(.Z,true)
    case 37,45,80: smoke_key(.LCTRL,false); smoke_key(.Z,false)
    case 40,83: smoke_key(.LCTRL,true); smoke_key(.Y,true)
    case 41,84: smoke_key(.LCTRL,false); smoke_key(.Y,false)
    case 39,43,47,82,86: store_smoke_select(a,s.first)
    case 48,49: store_smoke_hover_text(a,e.node_by_id(g,s.second).name)
    case 50,59,68,100: smoke_button(.LEFT,true)
    case 51,60,69,101: smoke_button(.LEFT,false)
    case 52,61,70,102: smoke_key(.LCTRL,true); smoke_key(.A,true)
    case 53,103: smoke_key(.LCTRL,false); smoke_key(.A,false); smoke_text(a,"right")
    case 54,63,72,104: smoke_key(.RETURN,true)
    case 55,64,73,105: smoke_key(.RETURN,false)
    case 57,58: store_smoke_hover_text(a,"Enter value or connect a wire")
    case 62: smoke_key(.LCTRL,false); smoke_key(.A,false); smoke_text(a,"11")
    case 66,67: store_smoke_hover_text(a,"7")
    case 71: smoke_key(.LCTRL,false); smoke_key(.A,false); smoke_text(a,"9")
    case 87:
        s.swap_first=e.create_node(&a.project,g,.Variable,g.root_scope,{},"i32")
        smoke_expect(e.record_variable_name(g,s.swap_first,"left")=="" && e.record_store_mode(&a.project,g,s.swap_first,":=")=="","Swap draft begins as an inferred Store")
        smoke_expect(e.connect_exec(&a.project,g,s.second,s.swap_first)=="","Swap follows declaration tuple")
        read:=store_smoke_read(a,g,"right"); smoke_expect(e.connect_value(&a.project,g,read,0,s.swap_first,0)=="","Swap RHS has a wired Read")
        store_smoke_select(a,s.swap_first); frame_procedure_flow(a)
    case 88,89: store_smoke_hover_text(a,"= Assign")
    case 90: smoke_button(.LEFT,true)
    case 91: smoke_button(.LEFT,false)
    case 93,94: store_smoke_hover_text(a,"Add assignment row")
    case 95: smoke_button(.LEFT,true)
    case 96: smoke_button(.LEFT,false)
    case 98,99: store_smoke_hover_text(a,e.node_by_id(g,s.swap_second).name)
    case 107:
        left:=store_smoke_read(a,g,"left"); smoke_expect(e.connect_value(&a.project,g,left,0,s.swap_second,0)=="","Second assignment RHS reads the original left value")
        report:=e.create_call(&a.project,g,g.root_scope,{},0,"store_report",[]e.Parameter{{name="left",type_name="i32"},{name="right",type_name="i32"}},nil)
        smoke_expect(e.connect_exec(&a.project,g,s.swap_second,report)=="","Report executes after simultaneous assignment")
        read_left,read_right:=store_smoke_read(a,g,"left"),store_smoke_read(a,g,"right")
        smoke_expect(e.connect_value(&a.project,g,read_left,0,report,0)=="" && e.connect_value(&a.project,g,read_right,0,report,1)=="","Report observes both assigned variables")
        store_smoke_select(a,s.swap_first); frame_procedure_flow(a)
    case 110,111: smoke_hover_menu_command(a,.File,"Save")
    case 112: smoke_button(.LEFT,true)
    case 113: smoke_button(.LEFT,false)
    case 117: store_smoke_reopen(a)
    case 121: start_compiler(a,.Build,true); s.started=true
    case 122: store_smoke_select(a,s.first)
    case 123,124: store_smoke_hover_text(a,"i32")
    case 125: smoke_button(.LEFT,true)
    case 126: smoke_button(.LEFT,false)
    case 127: smoke_key(.LCTRL,true); smoke_key(.A,true)
    case 128: smoke_key(.LCTRL,false); smoke_key(.A,false); smoke_text(a,"i64")
    case 129: smoke_key(.RETURN,true)
    case 130: smoke_key(.RETURN,false)
    case 132,133: smoke_mouse({a.canvas.x+20,a.canvas.y+a.canvas.height-20})
    case 134: smoke_button(.LEFT,true)
    case 135: smoke_button(.LEFT,false)
    case 136: smoke_key(.LCTRL,true); smoke_key(.Z,true)
    case 137: smoke_key(.LCTRL,false); smoke_key(.Z,false)
    case 139: store_smoke_select(a,s.first)
    }
    if frame>145 && s.started && s.source_first==0 && a.process_job!=nil && a.process_reported && e.job_done(a.process_job) { store_smoke_source(a,frame) }
    if s.source_first!=0 {
        step:=frame-s.source_frame
        if step==2 || step==3 { store_smoke_hover_text(a,":= Infer type") }
        if step==4 { smoke_button(.LEFT,true) }
        if step==5 { smoke_button(.LEFT,false) }
        if step==7 || step==8 { store_smoke_hover_text(a,"Add assignment row") }
        if step==9 { smoke_button(.LEFT,true) }
        if step==10 { smoke_button(.LEFT,false) }
    }
}

store_sidebar_smoke_verify :: proc(a:^Editor,frame:int) -> bool {
    s:=&store_sidebar_smoke_state; g:=current_graph(a); if g==nil { return false }
    first:=e.node_by_id(g,s.first)
    switch frame {
    case 6: smoke_expect(e.store_statement_mode(first)==":=" && store_smoke_first_input(g,s.first).id==s.initial_socket,"Native inferred mode preserves value socket identity")
    case 11: smoke_expect(e.store_statement_mode(first)==":" && first.type_name=="i32","Native explicit type mode is available")
    case 16: smoke_expect(first.kind==.Declare && store_smoke_first_input(g,s.first)==nil,"Native zero mode omits the initializer socket")
    case 21: smoke_expect(first.kind==.Variable && store_smoke_first_input(g,s.first).id==s.initial_socket && store_smoke_first_input(g,s.first).default_value=="7","Native mode switch restores initializer socket and entered value")
    case 26:
        rows:=e.store_statement_members(g,s.first); smoke_expect(len(rows)==2,"Native Add assignment row creates a tuple"); s.second=rows[1]; delete(rows)
    case 31,42: smoke_expect(e.node_by_id(g,s.second)==nil && first.assignment_group==0,"Native removal and Redo reduce the tuple to one statement")
    case 38,46: smoke_expect(e.node_by_id(g,s.second)!=nil && first.assignment_group!=0,"Undo restores the same row and grouping")
    case 56: smoke_expect(e.node_by_id(g,s.second).name=="right","Native row name editor changes the selected tuple row")
    case 65: smoke_expect(store_smoke_first_input(g,s.second).default_value=="11","Native second row default editor records its initializer")
    case 74,85: smoke_expect(store_smoke_first_input(g,s.first).default_value=="9","Native value editing and Redo update the first row")
    case 81: smoke_expect(store_smoke_first_input(g,s.first).default_value=="7","Undo restores inline value editing")
    case 92:
        n:=e.node_by_id(g,s.swap_first); smoke_expect(n.kind==.Assign && n.callee_id==s.first,"Native assignment mode binds the existing declared variable")
    case 97:
        rows:=e.store_statement_members(g,s.swap_first); smoke_expect(len(rows)==2,"Assignment sidebar creates multiple targets"); s.swap_second=rows[1]; delete(rows)
    case 106: smoke_expect(e.node_by_id(g,s.swap_second).name=="right" && e.node_by_id(g,s.swap_second).callee_id==s.second,"Assignment target editing binds the existing second variable")
    case 108:
        smoke_expect(generate_project(a,false),"Authored declaration and assignment tuples generate valid source")
        smoke_expect(!a.moving && !a.grab && !a.box_select && a.wire_node==0,"Sidebar typing does not start canvas gestures")
        smoke_expect(capture_editor(a,e.join_path(e.metadata_dir(a.root),"store-sidebar.png")),"Store sidebar screenshot stays local")
    case 114: smoke_expect(!a.dirty,"Save persists tuple rows and wired assignment inputs")
    case 118:
        rows:=e.store_statement_members(g,s.swap_first); smoke_expect(len(rows)==2 && rows[1]==s.swap_second && e.node_by_id(g,s.swap_second).callee_id==s.second,"Reopen preserves assignment rows and storage bindings"); delete(rows)
        smoke_expect(store_smoke_first_input(g,s.first).default_value=="9" && store_smoke_first_input(g,s.second).default_value=="11","Reopen preserves each declaration initializer")
    case 131:
        smoke_expect(first.type_name=="i64" && store_smoke_first_input(g,s.first).id==s.initial_socket && e.node_by_id(g,s.swap_first).type_name=="i64","Native Value type editor preserves sockets and updates bound assignment targets")
    case 138: smoke_expect(first.type_name=="i32" && e.node_by_id(g,s.swap_first).type_name=="i32","Undo restores the declaration value type and its assignment consumers")
    case 140: smoke_expect(capture_editor(a,e.join_path(e.metadata_dir(a.root),"declaration-sidebar.png")),"Declaration sidebar screenshot stays local")
    }
    if s.source_first!=0 && frame>=s.source_frame+11 {
        sync.mutex_lock(&a.process_job.mutex); output:=strings.clone(strings.to_string(a.process_job.output)); sync.mutex_unlock(&a.process_job.mutex)
        if a.process_job.exit_code!=0 { fmt.eprintln(output) }
        smoke_expect(a.process_job.exit_code==0 && strings.contains(output,"native-store-result: 11 9"),"Generated multi assignment swaps the original RHS values before either write")
        rows:=e.store_statement_members(g,s.source_first); smoke_expect(g.read_only && len(rows)==2 && e.store_statement_mode(e.node_by_id(g,s.source_first))==":" && a.selected==s.source_first,"Native disabled source controls preserve the parsed typed tuple"); delete(rows)
        smoke_expect(capture_editor(a,e.join_path(e.metadata_dir(a.root),"source-store-sidebar.png")),"Read-only Store sidebar screenshot stays local")
        s.done=true; fmt.println("Store sidebar smoke passed: native declaration modes, preserved initializer sockets, add/remove tuple rows, name/type/default editing, Undo/Redo, assignment storage bindings, wired RHS, save/reopen, simultaneous swap compile/run, read-only source controls."); return true
    }
    return false
}
