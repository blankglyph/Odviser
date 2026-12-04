package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import e "../engine"
import ui "../ui"

Read_Address_Smoke_State :: struct {
    graph,store,address,value,mutate,report,output,original_link,source_read:e.Id,
    position:e.Vec2,
    started,done:bool,
}
read_address_smoke_state:Read_Address_Smoke_State

read_address_smoke_hover_checkbox :: proc(a:^Editor,id:e.Id) {
    g:=current_graph(a); n:=e.node_by_id(g,id); r:=variable_address_rect(a,g,n)
    smoke_mouse({r.x+10*g.zoom,r.y+r.height/2})
}
read_address_smoke_reopen :: proc(a:^Editor) {
    root:=strings.clone(a.root); other:=e.join_path(root,"other-project"); _=os.make_directory_all(other); blank:=e.new_project()
    smoke_expect(e.save_project(other,&blank)=="","Temporary Read address project stays local")
    smoke_expect(open_project_directory(a,other),"Switch away from saved Read address project")
    smoke_expect(open_project_directory(a,root),"Reopen saved address mode and typed wires")
}
read_address_smoke_source_view :: proc(a:^Editor) {
    catalog:=e.build_catalog(e.absolute_path("tests/fixtures/read_address"),&e.Config{target="windows_amd64"}); entry:^e.Catalog_Entry
    for &item in catalog.entries { if item.kind==.Procedure && item.name=="address_view" { entry=&item; break } }
    smoke_expect(entry!=nil,"Read address local source fixture has a procedure body")
    a.view=e.body_projection(entry,&catalog); a.viewing=true; a.view_mode=.VisualCode; a.view_key=""; a.body_entry_key=""; a.scope=a.view.root_scope
    g:=current_graph(a); g.pan={}; g.zoom=1; a.selected=0; clear(&a.selection); a.inspect_id=0
    for &n in g.nodes {
        if n.kind==.Read && n.name=="local" && n.read_address { read_address_smoke_state.source_read=n.id; n.position={-180,-140}; a.selected=n.id; a.selection[n.id]=true }
        else if n.kind==.Read && n.name=="local" { n.position={60,-140} }
        else { n.position={800+f32(n.id%10)*280,500+f32(n.id/10)*190} }
    }
    smoke_expect(read_address_smoke_state.source_read!=0,"Source &local is represented by a checked Read")
}

read_address_smoke_input :: proc(a:^Editor,frame:int) {
    s:=&read_address_smoke_state; if s.done { return }; if frame>0 { smoke_mouse(smoke_pointer) }; g:=current_graph(a)
    switch frame {
    case 0:
        s.graph=e.create_graph(&a.project,"main",".","main"); open_graph(a,s.graph); g=current_graph(a)
        s.store=e.create_node(&a.project,g,.Variable,g.root_scope,{-410,45},"i32"); smoke_expect(e.record_variable_name(g,s.store,"value")=="","Native Store has an addressable variable name")
        for socket in e.node_by_id(g,s.store).inputs { if socket.kind==.Value { smoke_expect(e.set_input_default(g,s.store,socket.id,"7")=="","Native Store starts with seven") } }
        s.address=e.create_node(&a.project,g,.Read,g.root_scope,{-160,-160},"i32"); smoke_expect(e.record_variable_name(g,s.address,"value")=="","Read binds to the local Store")
        s.value=e.create_node(&a.project,g,.Read,g.root_scope,{-160,75},"i32"); smoke_expect(e.record_variable_name(g,s.value,"value")=="","Independent Read binds to the same Store")
        s.mutate=e.create_call(&a.project,g,g.root_scope,{80,-160},0,"mutate",[]e.Parameter{{name="value",type_name="^i32"}},nil)
        s.report=e.create_call(&a.project,g,g.root_scope,{320,-160},0,"report",[]e.Parameter{{name="value",type_name="i32"}},nil)
        entry:=e.scope_by_id(g,g.root_scope).entry; e.node_by_id(g,entry).position={-410,-160}
        smoke_expect(e.connect_exec(&a.project,g,entry,s.store)=="" && e.connect_exec(&a.project,g,s.store,s.mutate)=="" && e.connect_exec(&a.project,g,s.mutate,s.report)=="","Store and native calls have an explicit execution sequence")
        smoke_expect(e.connect_value(&a.project,g,s.address,0,s.report,0)=="","A value Read begins connected to a value consumer")
        s.original_link=g.links[len(g.links)-1].id; s.output=e.node_by_id(g,s.address).outputs[0].id; s.position=e.node_by_id(g,s.address).position
        g.pan={}; g.zoom=.8; a.selected=s.address; a.selection[s.address]=true
        smoke_expect(os.write_entire_file(e.join_path(a.root,"helpers.odin"),"package main\nimport \"core:fmt\"\nmutate :: proc(value:^i32) { value^ = 42 }\nreport :: proc(value:i32) { if value!=42 { panic(\"Read address must reference actual storage\") }; fmt.printf(\"native-read-address-result: %d\\n\",value) }\n")==nil,"Native Read address helper stays local")
    case 1,2: read_address_smoke_hover_checkbox(a,s.address)
    case 3: smoke_button(.LEFT,true)
    case 4: smoke_button(.LEFT,false)
    case 6: smoke_mouse({a.canvas.x+30,a.canvas.y+a.canvas.height-30})
    case 7: smoke_key(.LCTRL,true); smoke_key(.Z,true)
    case 8: smoke_key(.LCTRL,false); smoke_key(.Z,false)
    case 10: smoke_key(.LCTRL,true); smoke_key(.Y,true)
    case 11: smoke_key(.LCTRL,false); smoke_key(.Y,false)
    case 14:
        for index:=len(g.links)-1; index>=0; index-=1 { if g.links[index].id==s.original_link { ordered_remove(&g.links,index) } }
        smoke_expect(e.connect_value(&a.project,g,s.address,0,s.mutate,0)=="","Checked Read connects directly to a pointer procedure input")
        smoke_expect(e.connect_value(&a.project,g,s.value,0,s.report,0)=="","A normal Read supplies the value consumer independently")
    case 16,17: read_address_smoke_hover_checkbox(a,s.address)
    case 18: smoke_button(.LEFT,true)
    case 19: smoke_button(.LEFT,false)
    case 21: smoke_mouse({a.canvas.x+30,a.canvas.y+a.canvas.height-30})
    case 22: smoke_key(.LCTRL,true); smoke_key(.Z,true)
    case 23: smoke_key(.LCTRL,false); smoke_key(.Z,false)
    case 26,27: smoke_hover_menu_command(a,.File,"Save")
    case 28: smoke_button(.LEFT,true)
    case 29: smoke_button(.LEFT,false)
    case 32: read_address_smoke_reopen(a)
    case 35: read_address_smoke_source_view(a)
    case 36,37: read_address_smoke_hover_checkbox(a,s.source_read)
    case 38: smoke_button(.LEFT,true)
    case 39: smoke_button(.LEFT,false)
    case 43:
        a.viewing=false; a.view_key=""; open_graph(a,s.graph); g=current_graph(a); g.pan={}; g.zoom=.8; a.selected=s.address; clear(&a.selection); a.selection[s.address]=true
    case 45: start_compiler(a,.Build,true); s.started=true
    }
}

read_address_smoke_verify :: proc(a:^Editor,frame:int) -> bool {
    s:=&read_address_smoke_state; g:=current_graph(a); if g==nil { return false }; address:=e.node_by_id(g,s.address); value:=e.node_by_id(g,s.value)
    switch frame {
    case 5:
        smoke_expect(address.read_address && address.type_name=="i32" && address.outputs[0].type_name=="^i32" && address.outputs[0].name=="address","Clicking Address (&) changes the Read's typed output to a pointer")
        smoke_expect(address.outputs[0].id==s.output && g.links[len(g.links)-1].id==s.original_link && g.links[len(g.links)-1].broken,"Checkbox preserves the socket and incompatible value wire")
        smoke_expect(!value.read_address && value.outputs[0].type_name=="i32","Another Read of the same Store still outputs its ordinary value")
        smoke_expect(address.position==s.position && !a.grab && !a.moving && a.wire_node==0,"A checkbox click does not drag the Read or start a wire")
    case 9: smoke_expect(!address.read_address && address.outputs[0].type_name=="i32" && !g.links[len(g.links)-1].broken,"Native undo restores value mode and repairs its wire")
    case 12: smoke_expect(address.read_address && address.outputs[0].type_name=="^i32" && g.links[len(g.links)-1].broken,"Native redo restores pointer mode and its incompatible wire indication")
    case 20:
        broken:=false; for link in g.links { if link.from_node==s.address { broken=link.broken } }
        smoke_expect(!address.read_address && broken && !generate_project(a,false),"Unchecking an attached pointer input marks the wire broken and blocks generation")
    case 24: smoke_expect(address.read_address && generate_project(a,false),"Undo restores the checked Read and valid direct pointer input")
    case 30: smoke_expect(!a.dirty,"Save persists the native Read checkbox")
    case 33:
        smoke_expect(address!=nil && address.read_address && address.outputs[0].id==s.output && address.outputs[0].type_name=="^i32" && !value.read_address && len(g.links)==5,"Native save/reopen preserves independent Read modes, sockets, and typed wires")
        smoke_expect(capture_editor(a,e.join_path(e.metadata_dir(a.root),"read-address.png")),"Checked and unchecked authored Reads screenshot saved")
    case 40:
        source:=e.node_by_id(g,s.source_read)
        smoke_expect(g.read_only && source!=nil && source.read_address && source.name=="local" && source.outputs[0].type_name=="^i32","A source &variable shows a checked Read whose control remains read-only")
        smoke_expect(capture_editor(a,e.join_path(e.metadata_dir(a.root),"source-read-address.png")),"Source address Read screenshot saved")
    }
    if s.started && a.process_job!=nil && a.process_reported && e.job_done(a.process_job) {
        sync.mutex_lock(&a.process_job.mutex); output:=strings.clone(strings.to_string(a.process_job.output)); sync.mutex_unlock(&a.process_job.mutex)
        if a.process_job.exit_code!=0 { fmt.eprintln(output) }
        smoke_expect(a.process_job.exit_code==0 && strings.contains(output,"native-read-address-result: 42"),"A native checked Read mutates actual storage and an ordinary Read observes forty-two")
        s.done=true; fmt.println("Read address smoke passed: native checkbox, typed pointer output, independent value Read, preserved sockets and incompatible wires, undo/redo, save/reopen, read-only source checkbox, compile/run actual storage mutation."); return true
    }
    return false
}
