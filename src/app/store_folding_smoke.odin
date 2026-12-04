package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import e "../engine"
import gfx "../desktop"

Store_Folding_Smoke_State :: struct { graph,call,left,right,report,raw,then_socket:e.Id, started,done:bool, source_call:e.Id, source_frame:int }
store_folding_smoke_state:Store_Folding_Smoke_State

store_folding_smoke_input :: proc(a:^Editor,frame:int) {
    s:=&store_folding_smoke_state; if s.done { return }; if frame>0 { smoke_mouse(smoke_pointer) }; g:=current_graph(a)
    switch frame {
    case 0:
        a.project=e.new_project(); s.graph=e.create_graph(&a.project,"main",".","main"); open_graph(a,s.graph); g=current_graph(a)
        literal:=e.create_node(&a.project,g,.Variable,g.root_scope,{},"i32"); _=e.record_variable_name(g,literal,"count")
        for socket in e.node_by_id(g,literal).inputs { if socket.kind==.Value { _=e.set_input_default(g,literal,socket.id,"0") } }
        s.call=e.create_call(&a.project,g,g.root_scope,{},0,"produce",nil,[]e.Parameter{{name="first",type_name="i32"},{name="second",type_name="i32"}})
        s.left=e.create_node(&a.project,g,.Variable,g.root_scope,{},"i32"); _=e.record_variable_name(g,s.left,"left")
        s.right=e.create_node(&a.project,g,.Variable,g.root_scope,{},"i32"); _=e.record_variable_name(g,s.right,"right")
        s.report=e.create_call(&a.project,g,g.root_scope,{},0,"report",[]e.Parameter{{name="value",type_name="i32"}},nil)
        read:=e.create_node(&a.project,g,.Read,g.root_scope,{},"i32"); _=e.record_variable_name(g,read,"right")
        for pair in ([][2]e.Id{{e.scope_by_id(g,g.root_scope).entry,literal},{literal,s.call},{s.call,s.left},{s.left,s.right},{s.right,s.report}}) { smoke_expect(e.connect_exec(&a.project,g,pair[0],pair[1])=="","Stores have real execution order") }
        smoke_expect(e.connect_value(&a.project,g,s.call,0,s.left,0)=="" && e.connect_value(&a.project,g,s.call,1,s.right,0)=="" && e.connect_value(&a.project,g,read,0,s.report,0)=="","Call results feed adjacent ordered Stores")
        call:=e.node_by_id(g,s.call); s.then_socket=e.execution_output_socket(call); for socket in call.outputs { if socket.kind==.Value { s.raw=socket.id; break } }
        a.selected=s.call; a.selection[s.call]=true; layout_procedure_scope(g,g.root_scope,e.flow_layout_width(g)); frame_procedure_flow(a,s.call); g.zoom=1; a.framed=true
        smoke_expect(os.write_entire_file(e.join_path(a.root,"helpers.odin"),"package main\nimport \"core:fmt\"\nproduce :: proc()->(i32,i32) { return 7,9 }\nreport :: proc(value:i32) { fmt.printf(\"native-fold-result: %d\\n\",value) }\n")==nil,"Folding fixture helper is local")
    case 1,2: variable_smoke_hover_button(a,"Expand assignments")
    case 3: smoke_button(.LEFT,true)
    case 4: smoke_button(.LEFT,false)
    case 6: smoke_mouse({a.canvas.x+20,a.canvas.y+a.canvas.height-20}); a.ui.focus_id=0
    case 7: smoke_key(.LCTRL,true); smoke_key(.Z,true)
    case 8: smoke_key(.LCTRL,false); smoke_key(.Z,false)
    case 10: smoke_key(.LCTRL,true); smoke_key(.Y,true)
    case 11: smoke_key(.LCTRL,false); smoke_key(.Y,false)
    case 13:
        a.selected=s.call; clear(&a.selection); a.selection[s.call]=true
    case 14,15: variable_smoke_hover_button(a,"Collapse assignments")
    case 16: smoke_button(.LEFT,true)
    case 17: smoke_button(.LEFT,false)
    case 19:
        r:=folded_store_rect(a,g,e.node_by_id(g,s.right)); smoke_mouse({r.x+8*g.zoom,r.y+r.height/2})
    case 20: smoke_button(.LEFT,true)
    case 21: smoke_button(.LEFT,false)
    case 23,24: variable_smoke_hover_name(a,s.right)
    case 25: smoke_button(.LEFT,true)
    case 26: smoke_button(.LEFT,false)
    case 27: smoke_key(.LCTRL,true); smoke_key(.A,true)
    case 28: smoke_key(.LCTRL,false); smoke_key(.A,false); smoke_text(a,"renamed")
    case 29: smoke_key(.RETURN,true)
    case 30: smoke_key(.RETURN,false)
    case 32,33: smoke_hover_menu_command(a,.File,"Save")
    case 34: smoke_button(.LEFT,true)
    case 35: smoke_button(.LEFT,false)
    case 38: start_compiler(a,.Build,true); s.started=true
    }
    if frame>42 && s.started && a.process_job!=nil && a.process_reported && e.job_done(a.process_job) && s.source_call==0 {
        source:=e.join_path(a.root,"source-fixture"); _=os.make_directory_all(source)
        smoke_expect(os.write_entire_file(e.join_path(source,"main.odin"),"package source\nproduce :: proc()->i32 { return 7 }\nmain :: proc(){ value:=produce(); _=value }\n")==nil,"Source folding fixture stays local")
        e.destroy_job(a.index_job); a.index_job=nil; a.catalog=new(e.Catalog); a.catalog^=e.build_catalog(source,&a.project.config)
        entry:^e.Catalog_Entry; for &item in a.catalog.entries { if item.kind==.Procedure && item.name=="main" { entry=&item; break } }; smoke_expect(entry!=nil,"Source folding fixture is indexed"); open_body(a,entry)
        g=current_graph(a); for node in g.nodes { if node.kind==.Call { s.source_call=node.id; break } }; a.selected=s.source_call; clear(&a.selection); a.selection[s.source_call]=true; s.source_frame=frame
    }
    if s.source_call!=0 {
        step:=frame-s.source_frame
        if step==2 || step==3 { variable_smoke_hover_button(a,"Expand assignments") }
        if step==4 { smoke_button(.LEFT,true) }; if step==5 { smoke_button(.LEFT,false) }
        if step==7 { smoke_mouse({a.canvas.x+20,a.canvas.y+a.canvas.height-20}); a.ui.focus_id=0 }
        if step==8 { smoke_key(.LCTRL,true); smoke_key(.Z,true) }; if step==9 { smoke_key(.LCTRL,false); smoke_key(.Z,false) }
        if step==11 { smoke_key(.LCTRL,true); smoke_key(.Y,true) }; if step==12 { smoke_key(.LCTRL,false); smoke_key(.Y,false) }
        if step==14 || step==15 { smoke_hover_menu_command(a,.File,"Save") }; if step==16 { smoke_button(.LEFT,true) }; if step==17 { smoke_button(.LEFT,false) }
        if step==19 { entry:=e.catalog_entry(a.catalog,a.body_entry_key); open_body(a,entry); g=current_graph(a); smoke_expect(e.node_by_id(g,s.source_call).stores_expanded,"Reopening source view restores saved assignment expansion") }
    }
}

store_folding_smoke_verify :: proc(a:^Editor,frame:int) -> bool {
    s:=&store_folding_smoke_state; g:=current_graph(a); if g==nil { return false }
    if s.source_call==0 {
        call:=e.node_by_id(g,s.call)
        switch frame {
        case 0:
            smoke_expect(len(e.folded_call_stores(g,call))==2 && !e.flow_node_visible(g,e.node_by_id(g,s.left)) && !e.flow_node_visible(g,e.node_by_id(g,s.right)),"Adjacent multi-result Stores fold into attached rows")
            node,socket:=e.flow_socket_endpoint(g,s.call,s.then_socket,true); smoke_expect(node==s.right && socket==e.execution_output_socket(e.node_by_id(g,s.right)),"Displayed Call.then resolves to the last Store.then")
            raw_node,raw_socket:=e.flow_socket_endpoint(g,s.call,s.raw,true); smoke_expect(raw_node==s.call && raw_socket==s.raw,"Original raw call outputs remain separately addressable")
            smoke_expect(capture_editor(a,e.join_path(e.metadata_dir(a.root),"folded-authored.png")),"Folded authored screenshot is local")
        case 5: smoke_expect(call.stores_expanded && e.flow_node_visible(g,e.node_by_id(g,s.left)) && e.flow_node_visible(g,e.node_by_id(g,s.right)),"Native Expand assignments reveals real ordered Store nodes")
        case 9: smoke_expect(!call.stores_expanded,"Native Undo restores folded assignment display")
        case 12: smoke_expect(call.stores_expanded,"Native Redo restores expansion")
        case 18: smoke_expect(!call.stores_expanded,"Native Collapse assignments attaches rows again")
        case 22: smoke_expect(a.selected==s.right,"Clicking an attached variable row selects its actual Store")
        case 31:
            smoke_expect(e.node_by_id(g,s.right).name=="renamed" && !a.moving && !a.grab && a.wire_node==0,"Attached row naming edits actual Store without graph gestures")
        case 36: smoke_expect(!a.dirty,"Native Save persists folded authored graph")
        }
    } else {
        step:=frame-s.source_frame; call:=e.node_by_id(g,s.source_call)
        if step==6 { smoke_expect(call.stores_expanded,"Read-only source display supports native assignment expansion") }
        if step==10 { smoke_expect(!call.stores_expanded,"Source expansion is undoable through saved view layouts") }
        if step==13 { smoke_expect(call.stores_expanded,"Source expansion redo reapplies its saved layout") }
        if step>=20 {
            sync.mutex_lock(&a.process_job.mutex); output:=strings.clone(strings.to_string(a.process_job.output)); sync.mutex_unlock(&a.process_job.mutex)
            if a.process_job.exit_code!=0 { fmt.eprintln(output) }; smoke_expect(a.process_job.exit_code==0 && strings.contains(output,"native-fold-result: 9"),"Folded display preserves generated Store sequence and runtime value")
            smoke_expect(capture_editor(a,e.join_path(e.metadata_dir(a.root),"folded-source.png")),"Source folding screenshot is local")
            s.done=true; fmt.println("Store folding smoke passed: multi-result attached rows, raw outputs, final Store execution proxy, native expand/collapse, authored and source undo/redo, row selection/name editing, saved source layout, compile/run."); return true
        }
    }
    return false
}
