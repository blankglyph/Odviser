package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import e "../engine"
import ui "../ui"

Declaration_Smoke_State :: struct {
    graph,declaration,address,value,before,mutate,after,source_declaration:e.Id,
    output,address_output,value_output:e.Id,
    position:e.Vec2,
    started,done:bool,
}
declaration_smoke_state:Declaration_Smoke_State

declaration_smoke_hover_field :: proc(a:^Editor,type_field:bool) {
    g:=current_graph(a); n:=e.node_by_id(g,declaration_smoke_state.declaration); r:=variable_name_rect(a,g,n)
    if type_field { r=declaration_type_rect(a,g,n) }
    smoke_mouse({r.x+r.width/2,r.y+r.height/2})
}
declaration_smoke_hover_blank :: proc(a:^Editor) { smoke_mouse({a.canvas.x+30,a.canvas.y+a.canvas.height-30}) }
declaration_smoke_reopen :: proc(a:^Editor) {
    root:=strings.clone(a.root); other:=e.join_path(root,"other-project"); _=os.make_directory_all(other); blank:=e.new_project()
    smoke_expect(e.save_project(other,&blank)=="","Temporary declaration project stays local")
    smoke_expect(open_project_directory(a,other),"Switch away from saved declarations")
    smoke_expect(open_project_directory(a,root),"Reopen declaration fields and typed storage bindings")
}
declaration_smoke_source_view :: proc(a:^Editor) {
    catalog:=e.build_catalog(e.absolute_path("tests/fixtures/declarations"),&e.Config{target="windows_amd64"}); entry:^e.Catalog_Entry
    for &item in catalog.entries { if item.kind==.Procedure && item.name=="declaration_view" { entry=&item; break } }
    smoke_expect(entry!=nil,"Declaration source fixture has a procedure body")
    a.view=e.body_projection(entry,&catalog); a.viewing=true; a.view_mode=.VisualCode; a.view_key=""; a.body_entry_key=""; a.scope=a.view.root_scope
    g:=current_graph(a); g.pan={}; g.zoom=.9; a.selected=0; clear(&a.selection); a.inspect_id=0
    for &n in g.nodes {
        if n.kind==.Declare && n.name=="local" && n.scope==g.root_scope { declaration_smoke_state.source_declaration=n.id; n.position={-200,-140}; a.selected=n.id; a.selection[n.id]=true }
        else if n.kind==.Entry && n.scope==g.root_scope { n.position={-440,-140} }
        else { n.position={150+f32(n.id%5)*230,400+f32(n.id/5)*150} }
    }
    smoke_expect(declaration_smoke_state.source_declaration!=0,"Source typed variable appears as a Declare card")
}

declaration_smoke_input :: proc(a:^Editor,frame:int) {
    s:=&declaration_smoke_state; if s.done { return }; if frame>0 { smoke_mouse(smoke_pointer) }; g:=current_graph(a)
    switch frame {
    case 0:
        s.graph=e.create_graph(&a.project,"main",".","main"); open_graph(a,s.graph); g=current_graph(a)
        s.declaration=e.create_node(&a.project,g,.Declare,g.root_scope,{-350,-190},"i32"); smoke_expect(e.record_variable_name(g,s.declaration,"value")=="","Native Declare has a variable name")
        s.address=e.create_node(&a.project,g,.Read,g.root_scope,{-115,95},"i32"); smoke_expect(e.record_variable_name(g,s.address,"value")=="" && e.set_read_address(g,s.address,true)=="","Address Read selects actual declared storage")
        s.value=e.create_node(&a.project,g,.Read,g.root_scope,{130,95},"i32"); smoke_expect(e.record_variable_name(g,s.value,"value")=="","Value Read selects declared storage independently")
        s.before=e.create_call(&a.project,g,g.root_scope,{-115,-190},0,"report",[]e.Parameter{{name="value",type_name="i32"}},nil)
        s.mutate=e.create_call(&a.project,g,g.root_scope,{130,-190},0,"mutate",[]e.Parameter{{name="value",type_name="^i32"}},nil)
        s.after=e.create_call(&a.project,g,g.root_scope,{375,-190},0,"report",[]e.Parameter{{name="value",type_name="i32"}},nil)
        entry:=e.scope_by_id(g,g.root_scope).entry; e.node_by_id(g,entry).position={-590,-190}
        for pair in ([][2]e.Id{{entry,s.declaration},{s.declaration,s.before},{s.before,s.mutate},{s.mutate,s.after}}) { smoke_expect(e.connect_exec(&a.project,g,pair[0],pair[1])=="","Declare participates in the procedure execution chain") }
        smoke_expect(e.connect_value(&a.project,g,s.declaration,0,s.before,0)=="","Declare value is available after execution")
        smoke_expect(e.connect_value(&a.project,g,s.address,0,s.mutate,0)=="" && e.connect_value(&a.project,g,s.value,0,s.after,0)=="","Declared storage supplies pointer and value consumers")
        s.output=e.node_by_id(g,s.declaration).outputs[1].id; s.address_output=e.node_by_id(g,s.address).outputs[0].id; s.value_output=e.node_by_id(g,s.value).outputs[0].id; s.position=e.node_by_id(g,s.declaration).position
        g.pan={}; g.zoom=.8; a.selected=s.declaration; a.selection[s.declaration]=true
        helper:="package main\nimport \"core:fmt\"\nmutate :: proc(value:^i32) { value^ = 42 }\nreport :: proc(value:i32) { fmt.printf(\"native-declaration-value: %d\\n\",value) }\n"
        smoke_expect(os.write_entire_file(e.join_path(a.root,"helpers.odin"),helper)==nil,"Native declaration helper stays local")
    case 1,2: declaration_smoke_hover_field(a,false)
    case 3: smoke_button(.LEFT,true)
    case 4: smoke_button(.LEFT,false)
    case 5: smoke_key(.LCTRL,true); smoke_key(.A,true)
    case 6: smoke_key(.LCTRL,false); smoke_key(.A,false); smoke_text(a,"worker_value")
    case 7: smoke_key(.RETURN,true)
    case 8: smoke_key(.RETURN,false)
    case 10,11: declaration_smoke_hover_blank(a)
    case 12: smoke_button(.LEFT,true)
    case 13: smoke_button(.LEFT,false)
    case 14: smoke_key(.LCTRL,true); smoke_key(.Z,true)
    case 15: smoke_key(.LCTRL,false); smoke_key(.Z,false)
    case 17: smoke_key(.LCTRL,true); smoke_key(.Y,true)
    case 18: smoke_key(.LCTRL,false); smoke_key(.Y,false)
    case 20,21: declaration_smoke_hover_field(a,true)
    case 22: smoke_button(.LEFT,true)
    case 23: smoke_button(.LEFT,false)
    case 24: smoke_key(.LCTRL,true); smoke_key(.A,true)
    case 25: smoke_key(.LCTRL,false); smoke_key(.A,false); smoke_text(a,"i64")
    case 26: smoke_key(.RETURN,true)
    case 27: smoke_key(.RETURN,false)
    case 29,30: declaration_smoke_hover_blank(a)
    case 31: smoke_button(.LEFT,true)
    case 32: smoke_button(.LEFT,false)
    case 33: smoke_key(.LCTRL,true); smoke_key(.Z,true)
    case 34: smoke_key(.LCTRL,false); smoke_key(.Z,false)
    case 36: smoke_key(.LCTRL,true); smoke_key(.Y,true)
    case 37: smoke_key(.LCTRL,false); smoke_key(.Y,false)
    case 39,40: declaration_smoke_hover_field(a,true)
    case 41: smoke_button(.LEFT,true)
    case 42: smoke_button(.LEFT,false)
    case 43: smoke_key(.LCTRL,true); smoke_key(.A,true)
    case 44: smoke_key(.LCTRL,false); smoke_key(.A,false); smoke_text(a,"bad type")
    case 45: smoke_key(.RETURN,true)
    case 46: smoke_key(.RETURN,false)
    case 48,49: smoke_hover_menu_command(a,.File,"Save")
    case 50: smoke_button(.LEFT,true)
    case 51: smoke_button(.LEFT,false)
    case 54: declaration_smoke_reopen(a)
    case 56,57: declaration_smoke_hover_field(a,true)
    case 58: smoke_button(.LEFT,true)
    case 59: smoke_button(.LEFT,false)
    case 60: smoke_key(.LCTRL,true); smoke_key(.A,true)
    case 61: smoke_key(.LCTRL,false); smoke_key(.A,false); smoke_text(a,"i32")
    case 62: smoke_key(.RETURN,true)
    case 63: smoke_key(.RETURN,false)
    case 65,66: smoke_hover_menu_command(a,.File,"Save")
    case 67: smoke_button(.LEFT,true)
    case 68: smoke_button(.LEFT,false)
    case 71: declaration_smoke_reopen(a)
    case 74: declaration_smoke_source_view(a)
    case 75,76:
        n:=e.node_by_id(g,s.source_declaration); r:=declaration_type_rect(a,g,n); smoke_mouse({r.x+r.width/2,r.y+r.height/2})
    case 77: smoke_button(.LEFT,true)
    case 78: smoke_button(.LEFT,false)
    case 79: smoke_text(a,"string")
    case 82:
        a.viewing=false; a.view_key=""; open_graph(a,s.graph); g=current_graph(a); g.pan={}; g.zoom=.8; a.selected=s.declaration; clear(&a.selection); a.selection[s.declaration]=true
    case 84: start_compiler(a,.Build,true); s.started=true
    }
}

declaration_smoke_verify :: proc(a:^Editor,frame:int) -> bool {
    s:=&declaration_smoke_state; g:=current_graph(a); if g==nil { return false }; declaration:=e.node_by_id(g,s.declaration); address:=e.node_by_id(g,s.address); value:=e.node_by_id(g,s.value)
    switch frame {
    case 9:
        smoke_expect(declaration.name=="worker_value" && address.name=="worker_value" && value.name=="worker_value" && address.callee_id==s.declaration && value.callee_id==s.declaration,"Native declaration name field updates each bound Read")
        smoke_expect(variable_card_title(declaration)=="Declare" && declaration.position==s.position && !a.grab && !a.moving && a.wire_node==0,"Declare keeps a fixed title while field typing does not drag the card")
    case 16: smoke_expect(declaration.name=="value" && address.name=="value" && value.name=="value","Undo restores declaration and references together")
    case 19: smoke_expect(declaration.name=="worker_value" && address.name=="worker_value","Redo restores declaration name editing")
    case 28:
        smoke_expect(declaration.type_name=="i64" && declaration.outputs[1].type_name=="i64" && address.outputs[0].type_name=="^i64" && value.outputs[0].type_name=="i64","Native type field updates declaration value and both Read modes")
        broken:=0; for link in g.links { if link.broken { broken+=1 } }; smoke_expect(broken==3 && !generate_project(a,false),"Changing declaration type preserves incompatible wires and blocks generation")
        smoke_expect(declaration.outputs[1].id==s.output && address.outputs[0].id==s.address_output && value.outputs[0].id==s.value_output && declaration.position==s.position,"Native type editing preserves sockets and card position")
    case 35: smoke_expect(declaration.type_name=="i32" && address.outputs[0].type_name=="^i32" && generate_project(a,false),"Undo restores declaration type and repairs consumers")
    case 38: smoke_expect(declaration.type_name=="i64" && address.outputs[0].type_name=="^i64" && !generate_project(a,false),"Redo restores the type edit and broken-wire state")
    case 47: smoke_expect(declaration.type_name=="bad type" && e.declaration_type_error(declaration)!="" && !generate_project(a,false),"An invalid type draft remains visible and blocks generation")
    case 52: smoke_expect(!a.dirty,"Save retains the unfinished declaration type")
    case 55: smoke_expect(declaration!=nil && declaration.type_name=="bad type" && !generate_project(a,false),"Reopening preserves invalid type text and validation")
    case 64: smoke_expect(declaration.type_name=="i32" && declaration.name=="worker_value" && address.read_address && generate_project(a,false),"Correcting type restores declaration execution and value/address consumers")
    case 69: smoke_expect(!a.dirty,"Save persists both declaration fields")
    case 72:
        smoke_expect(declaration!=nil && declaration.name=="worker_value" && declaration.type_name=="i32" && address.read_address && len(g.links)==7,"Save/reopen retains declaration fields, execution order, bindings, and typed wires")
        smoke_expect(capture_editor(a,e.join_path(e.metadata_dir(a.root),"declarations.png")),"Authored declaration card screenshot saved")
    case 80:
        source:=e.node_by_id(g,s.source_declaration)
        smoke_expect(g.read_only && source!=nil && source.kind==.Declare && source.name=="local" && source.type_name=="i32" && variable_card_title(source)=="Declare","Source declaration fields display parsed names/types and reject native editing")
        smoke_expect(capture_editor(a,e.join_path(e.metadata_dir(a.root),"source-declaration.png")),"Read-only source declaration card screenshot saved")
    }
    if s.started && a.process_job!=nil && a.process_reported && e.job_done(a.process_job) {
        sync.mutex_lock(&a.process_job.mutex); output:=strings.clone(strings.to_string(a.process_job.output)); sync.mutex_unlock(&a.process_job.mutex)
        if a.process_job.exit_code!=0 { fmt.eprintln(output) }
        smoke_expect(a.process_job.exit_code==0 && strings.contains(output,"native-declaration-value: 0\nnative-declaration-value: 42"),"A typed Declare starts zeroed then pointer mutation updates actual storage observed by value Read")
        s.done=true; fmt.println("Declaration smoke passed: fixed Declare title, native name/type fields, bound value/address Reads, execution order, preserved sockets and incompatible wires, focus without dragging, undo/redo, invalid drafts, save/reopen, read-only source fields, compile/run zeroed storage and actual pointer mutation."); return true
    }
    return false
}
