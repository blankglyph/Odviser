package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import e "../engine"
import gfx "../desktop"

Parameter_Inputs_Smoke :: struct {
    graph,entry,add,subtract,returned,source_entry:e.Id,
    source_frame:int,
    source_opened,far_opened,started,done:bool,
}
parameter_inputs_smoke_state:Parameter_Inputs_Smoke

parameter_inputs_socket :: proc(g:^e.Graph,id:e.Id,output:bool,index:int,kind:=e.Socket_Kind.Value) -> ^e.Socket {
    n:=e.node_by_id(g,id); if n==nil { return nil }; sockets:=n.inputs[:]; if output { sockets=n.outputs[:] }
    ordinal:=0; for &socket in sockets { if socket.kind!=kind { continue }; if ordinal==index { return &socket }; ordinal+=1 }
    return nil
}
parameter_inputs_hover_socket :: proc(a:^Editor,node:e.Id,output:bool,index:int,kind:=e.Socket_Kind.Value) {
    g:=current_graph(a); socket:=parameter_inputs_socket(g,node,output,index,kind)
    smoke_expect(socket!=nil,"Native parameter wire has a typed endpoint")
    point:=socket_position(a,g,e.node_by_id(g,node),socket.id,output)
    smoke_expect(gfx.contains(point,a.canvas),"Native parameter wire endpoint is on the canvas")
    smoke_mouse(point)
}
parameter_inputs_expect_link :: proc(g:^e.Graph,from:e.Id,out_index:int,to:e.Id,in_index:int,kind:=e.Socket_Kind.Value) {
    output,input:=parameter_inputs_socket(g,from,true,out_index,kind),parameter_inputs_socket(g,to,false,in_index,kind)
    smoke_expect(output!=nil && input!=nil,"Parameter wire keeps matching ports")
    link:=e.incoming(g,to,input.id)
    smoke_expect(link!=nil && link.from_node==from && link.from_socket==output.id,fmt.tprintf("Native socket dragging connects node %d port %d to node %d port %d (found link: %v)",from,out_index,to,in_index,link))
}
parameter_inputs_reopen :: proc(a:^Editor) {
    s:=&parameter_inputs_smoke_state; root:=strings.clone(a.root); other:=e.join_path(root,"other-project"); blank:=e.new_project()
    smoke_expect(e.save_project(other,&blank)=="","Parameter reopen fixture stays local")
    smoke_expect(open_project_directory(a,other) && open_project_directory(a,root),"Parameter nodes save and reopen")
    open_graph(a,s.graph); graph_sidebar_set_open(a,false); frame_procedure_flow(a)
}
parameter_inputs_create_main :: proc(a:^Editor) {
    s:=&parameter_inputs_smoke_state; main_id:=e.create_graph(&a.project,"main",".","main")
    g:=e.graph_by_id(&a.project,main_id); combine:=e.graph_by_id(&a.project,s.graph)
    call:=e.create_call(&a.project,g,g.root_scope,{},combine.id,combine.name,combine.params[:],combine.results[:])
    for &socket,index in e.node_by_id(g,call).inputs { if socket.kind==.Value { value:="14"; if socket.name=="b" { value="5" }; smoke_expect(e.set_input_default(g,call,socket.id,value)=="",fmt.tprintf("Call input %d is valid",index)) } }
    report:=e.create_call(&a.project,g,g.root_scope,{},0,"parameter_inputs_report",[]e.Parameter{{name="sum",type_name="i32"},{name="difference",type_name="i32"}},nil)
    smoke_expect(e.connect_exec(&a.project,g,e.scope_by_id(g,g.root_scope).entry,call)=="" && e.connect_exec(&a.project,g,call,report)=="","Main calls the parameter graph before reporting")
    smoke_expect(e.connect_value(&a.project,g,call,0,report,0)=="" && e.connect_value(&a.project,g,call,1,report,1)=="","Both arithmetic return values are consumed")
    open_graph(a,s.graph); frame_procedure_flow(a); a.dirty=true
}
parameter_inputs_open_source :: proc(a:^Editor,name:string) {
    e.destroy_job(a.index_job); a.index_job=nil
    a.catalog=new(e.Catalog); a.catalog^=e.build_catalog(a.root,&a.project.config)
    entry:^e.Catalog_Entry; for &item in a.catalog.entries { if item.kind==.Procedure && item.name==name { entry=&item; break } }
    smoke_expect(entry!=nil,"Generated parameter source procedure is indexed"); open_body(a,entry); graph_sidebar_set_open(a,false); frame_procedure_flow(a)
}

parameter_inputs_smoke_input :: proc(a:^Editor,frame:int) {
    s:=&parameter_inputs_smoke_state; if s.done { return }; if frame>0 { smoke_mouse(smoke_pointer) }; g:=current_graph(a)
    switch frame {
    case 0:
        a.project=e.new_project(); s.graph=e.create_graph(&a.project,"combine",".","main"); g=e.graph_by_id(&a.project,s.graph)
        append(&g.params,e.Parameter{id=e.new_id(&a.project),name="a",type_name="i32"},e.Parameter{id=e.new_id(&a.project),name="b",type_name="i32"})
        append(&g.results,e.Parameter{id=e.new_id(&a.project),name="sum",type_name="i32"},e.Parameter{id=e.new_id(&a.project),name="difference",type_name="i32"}); e.sync_signature(&a.project,s.graph)
        s.entry=e.scope_by_id(g,g.root_scope).entry; e.node_by_id(g,s.entry).position={-350,-85}
        s.add=e.create_node(&a.project,g,.Add,g.root_scope,{-60,-165},"i32")
        s.subtract=e.create_node(&a.project,g,.Subtract,g.root_scope,{-60,75},"i32")
        s.returned=e.create_node(&a.project,g,.Return,g.root_scope,{230,-85})
        open_graph(a,s.graph); graph_sidebar_set_open(a,false); g.pan={}; g.zoom=.85; a.framed=true
        helper:="package main\nimport \"core:fmt\"\nparameter_inputs_report :: proc(sum,difference:i32) { assert(sum==19 && difference==9); fmt.printf(\"native-parameter-inputs: %d %d\\n\",sum,difference) }\nparameter_marker :: proc() {}\nfar_parameter :: proc(value:i32)->i32 {\n"
        b:strings.Builder; strings.write_string(&b,helper)
        for _ in 0..<12 { strings.write_string(&b,"    parameter_marker()\n") }
        strings.write_string(&b,"    return value+3\n}\n")
        smoke_expect(os.write_entire_file(e.join_path(a.root,"helpers.odin"),strings.to_string(b))==nil,"Native parameter compiler/source fixtures stay local")
    case 2,12,22: parameter_inputs_hover_socket(a,s.entry,true,0)
    case 3,8,13,18,23,38: smoke_button(.LEFT,true)
    case 4: parameter_inputs_hover_socket(a,s.add,false,0)
    case 5,10,15,20,25,30,35,40: smoke_button(.LEFT,false)
    case 7,17: parameter_inputs_hover_socket(a,s.entry,true,1)
    case 9: parameter_inputs_hover_socket(a,s.add,false,1)
    case 14: parameter_inputs_hover_socket(a,s.subtract,false,0)
    case 19: parameter_inputs_hover_socket(a,s.subtract,false,1)
    case 24,29: parameter_inputs_hover_socket(a,s.returned,false,0)
    case 27:
        smoke_key(.LCTRL,true); smoke_key(.Z,true)
        parameter_inputs_hover_socket(a,s.add,true,0)
    case 28: smoke_key(.LCTRL,false); smoke_key(.Z,false); smoke_button(.LEFT,true)
    case 31,52: smoke_hover_graph_header(a,"Compact"); smoke_button(.LEFT,true)
    case 32,53: smoke_button(.LEFT,false)
    case 33: parameter_inputs_hover_socket(a,s.subtract,true,0); smoke_button(.LEFT,true)
    case 34: parameter_inputs_hover_socket(a,s.returned,false,1)
    case 37: parameter_inputs_hover_socket(a,s.entry,true,0,.Execution)
    case 39: parameter_inputs_hover_socket(a,s.returned,false,0,.Execution)
    case 42,43: smoke_mouse({a.canvas.x+20,a.canvas.y+a.canvas.height-20})
    case 44: smoke_button(.LEFT,true)
    case 45: smoke_button(.LEFT,false)
    case 46: smoke_key(.LCTRL,true); smoke_key(.Z,true)
    case 47: smoke_key(.LCTRL,false); smoke_key(.Z,false)
    case 49: smoke_key(.LCTRL,true); smoke_key(.Y,true)
    case 50: smoke_key(.LCTRL,false); smoke_key(.Y,false)
    case 54,55: smoke_hover_menu_command(a,.File,"Save")
    case 56: smoke_button(.LEFT,true)
    case 57: smoke_button(.LEFT,false)
    case 61: parameter_inputs_reopen(a)
    case 65: parameter_inputs_create_main(a)
    case 68: start_compiler(a,.Build,true); s.started=true
    }
    if frame>75 && s.started && !s.source_opened && a.process_job!=nil && a.process_reported && e.job_done(a.process_job) {
        parameter_inputs_open_source(a,"combine"); s.source_opened=true; s.source_frame=frame
    }
    if s.source_opened && !s.far_opened {
        step:=frame-s.source_frame
        if step==4 { s.source_entry=e.scope_by_id(g,g.root_scope).entry; a.selected=s.source_entry; clear(&a.selection); a.selection[s.source_entry]=true; a.inspect_id=0 }
        if step==5 || step==6 { operator_smoke_hover_choice(a,"Next use of a") }
        if step==7 { smoke_button(.LEFT,true) }
        if step==8 { smoke_button(.LEFT,false) }
        if step==10 { parameter_inputs_open_source(a,"far_parameter"); s.far_opened=true }
    }
    if s.far_opened {
        switch frame-s.source_frame {
        case 11: smoke_hover_graph_header(a,"Compact"); smoke_button(.LEFT,true)
        case 12: smoke_button(.LEFT,false)
        }
    }
}

parameter_inputs_smoke_verify :: proc(a:^Editor,frame:int) -> bool {
    s:=&parameter_inputs_smoke_state; g:=current_graph(a); if g==nil { return false }
    switch frame {
    case 6: parameter_inputs_expect_link(g,s.entry,0,s.add,0)
    case 11: parameter_inputs_expect_link(g,s.entry,1,s.add,1)
    case 16: parameter_inputs_expect_link(g,s.entry,0,s.subtract,0)
    case 21: parameter_inputs_expect_link(g,s.entry,1,s.subtract,1)
    case 26: parameter_inputs_expect_link(g,s.entry,0,s.returned,0)
    case 31: parameter_inputs_expect_link(g,s.add,0,s.returned,0)
    case 36:
        smoke_expect(compact_flow(a),"Native Compact checkbox switches the authored graph to compact cards")
        parameter_inputs_expect_link(g,s.subtract,0,s.returned,1)
    case 41: parameter_inputs_expect_link(g,s.entry,0,s.returned,0,.Execution); smoke_expect(len(g.links)==7 && generate_project(a,false),"Direct Input wires form a complete typed arithmetic procedure")
    case 48: smoke_expect(len(g.links)==6 && e.incoming(g,s.returned,parameter_inputs_socket(g,s.returned,false,0,.Execution).id)==nil,"Undo removes the native execution wire")
    case 51:
        smoke_expect(len(g.links)==7 && generate_project(a,false),"Redo restores native wiring and generation")
        smoke_expect(capture_editor(a,e.join_path(e.metadata_dir(a.root),"compact-parameter-inputs.png")),"Compact authored wiring screenshot stays local")
    case 53:
        smoke_expect(!compact_flow(a) && len(g.links)==7,"Clearing Compact restores the standard cards with their connections")
        smoke_expect(capture_editor(a,e.join_path(e.metadata_dir(a.root),"parameter-inputs.png")),"Authored Input wiring screenshot stays local")
    case 58:
        if a.dirty { fmt.eprintln("Parameter Save status:",a.status,"focus:",a.ui.focus_id); _=capture_editor(a,e.join_path(e.metadata_dir(a.root),"parameter-save-failure.png")) }
        smoke_expect(!a.dirty,"Native Save persists direct typed parameter wires")
    case 62:
        smoke_expect(len(g.params)==2 && len(g.links)==7,"Save/reopen preserves procedure signature and wiring")
        parameter_inputs_expect_link(g,s.entry,0,s.add,0); parameter_inputs_expect_link(g,s.entry,1,s.add,1)
        parameter_inputs_expect_link(g,s.entry,0,s.subtract,0); parameter_inputs_expect_link(g,s.entry,1,s.subtract,1)
    }
    if s.source_opened && frame==s.source_frame+3 {
        sync.mutex_lock(&a.process_job.mutex); output:=strings.clone(strings.to_string(a.process_job.output)); sync.mutex_unlock(&a.process_job.mutex)
        if a.process_job.exit_code!=0 { fmt.eprintln(output) }
        smoke_expect(a.process_job.exit_code==0 && strings.contains(output,"native-parameter-inputs: 19 9"),"Native Input wiring generates arithmetic that compiles and returns both expected values")
        reads,direct:=0,0; root_entry:=e.scope_by_id(g,g.root_scope).entry
        for n in g.nodes { if n.kind==.Read && (n.name=="a" || n.name=="b") { reads+=1 } }
        for link in g.links { if link.from_node!=root_entry || link.broken { continue }; socket:=e.socket_by_id(e.node_by_id(g,root_entry),link.from_socket,true); if socket!=nil && socket.kind==.Value && (socket.name=="a" || socket.name=="b") { direct+=1 } }
        smoke_expect(g.read_only && reads==0 && direct==4,"Generated source arithmetic projects four direct Inputs wires with no nearby parameter Read cards")
        smoke_expect(strings.has_prefix(a.view_key,"body:v13:"),"Parameter projection uses a fresh saved-layout version")
        smoke_expect(capture_editor(a,e.join_path(e.metadata_dir(a.root),"source-parameter-inputs.png")),"Source projection Input wiring screenshot stays local")
    }
    if s.source_opened && !s.far_opened && frame==s.source_frame+9 {
        selected:=e.node_by_id(g,a.selected); direct:=false
        for link in g.links { if link.to_node!=a.selected || link.from_node!=s.source_entry { continue }; socket:=e.socket_by_id(e.node_by_id(g,s.source_entry),link.from_socket,true); if socket!=nil && socket.name=="a" { direct=true } }
        smoke_expect(selected!=nil && e.is_operator_node(selected) && direct,"Native Inputs Next use of a selects a direct arithmetic consumer")
    }
    if s.far_opened && frame>=s.source_frame+13 {
        reads,direct:=0,0; root_entry:=e.scope_by_id(g,g.root_scope).entry
        for n in g.nodes { if n.kind==.Read && n.name=="value" { reads+=1 } }
        for link in g.links { if link.from_node==root_entry { socket:=e.socket_by_id(e.node_by_id(g,root_entry),link.from_socket,true); if socket!=nil && socket.kind==.Value { direct+=1 } } }
        smoke_expect(g.read_only && reads==1 && direct==0,"Distant parameter use remains a nearby Read after a long execution chain")
        smoke_expect(compact_flow(a) && capture_editor(a,e.join_path(e.metadata_dir(a.root),"compact-source-flow.png")),"Indexed procedure bodies support the same Compact toggle")
        s.done=true; fmt.println("Parameter Inputs smoke passed: native typed socket dragging to arithmetic and Return, Undo/Redo, save/reopen, generated compile/run => 19 9, nearby source parameter direct wires, native Next use navigation, preserved distant Read and fresh layout version."); return true
    }
    return false
}
