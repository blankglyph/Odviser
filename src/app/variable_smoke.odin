package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import e "../engine"
import gfx "../desktop"
import ui "../ui"

Variable_Smoke_State :: struct {
    graph,store,fallback,read,output,initial,read_socket:e.Id,
    store_position,read_position:e.Vec2,
    started,done:bool,
}
variable_smoke_state:Variable_Smoke_State

variable_smoke_hover_name :: proc(a:^Editor,id:e.Id) {
    g:=current_graph(a); n:=e.node_by_id(g,id); r:=variable_name_rect(a,g,n)
    smoke_mouse({r.x+r.width/2,r.y+r.height/2})
}
variable_smoke_hover_blank :: proc(a:^Editor) { smoke_mouse({a.canvas.x+35,a.canvas.y+a.canvas.height-35}) }
variable_smoke_hover_button :: proc(a:^Editor,label:string) {
    for command in a.ui.commands {
        text,ok:=command.variant.(ui.Command_Text)
        if ok && text.str==label { smoke_mouse({f32(text.pos[0])+8,f32(text.pos[1])+8}); return }
    }
    smoke_expect(false,fmt.tprintf("Variable smoke button is visible: %s",label))
}
variable_smoke_reopen :: proc(a:^Editor) {
    root:=strings.clone(a.root); other:=e.join_path(root,"other-project"); _=os.make_directory_all(other); blank:=e.new_project()
    smoke_expect(e.save_project(other,&blank)=="","Temporary variable project stays local")
    smoke_expect(open_project_directory(a,other),"Switch away from the saved variable project")
    smoke_expect(open_project_directory(a,root),"Reload the saved variable project")
}
variable_smoke_input :: proc(a:^Editor,frame:int) {
    s:=&variable_smoke_state; if s.done { return }
    if frame>0 { smoke_mouse(smoke_pointer) }
    g:=current_graph(a)
    switch frame {
    case 0:
        s.graph=e.create_graph(&a.project,"main",".","main"); open_graph(a,s.graph); g=current_graph(a)
        s.store=e.create_node(&a.project,g,.Variable,g.root_scope,{-200,-160},"string")
        smoke_expect(e.record_variable_name(g,s.store,"worker_executable")=="","First Store has its own variable name")
        s.fallback=e.create_node(&a.project,g,.Variable,g.root_scope,{-200,90},"string")
        smoke_expect(e.record_variable_name(g,s.fallback,"fallback_path")=="","Second Store has a different variable name")
        for socket in e.node_by_id(g,s.store).inputs { if socket.kind==.Value { smoke_expect(e.set_input_default(g,s.store,socket.id,"worker seed")=="","Store accepts an unlinked string initializer") } }
        for socket in e.node_by_id(g,s.fallback).inputs { if socket.kind==.Value { s.initial=socket.id; smoke_expect(e.set_input_default(g,s.fallback,socket.id,"")=="","Second Store starts with an empty string initializer") } }
        s.read=e.create_node(&a.project,g,.Read,g.root_scope,{40,-50},"string")
        smoke_expect(e.record_variable_name(g,s.read,"worker_executable")=="","Read binds to the first Store")
        s.read_socket=e.node_by_id(g,s.read).outputs[0].id
        params:=[]e.Parameter{{name="value",type_name="string"}}
        s.output=e.create_call(&a.project,g,g.root_scope,{260,-160},0,"report",params,nil)
        entry:=e.scope_by_id(g,g.root_scope).entry; e.node_by_id(g,entry).position={-410,-160}
        smoke_expect(e.connect_exec(&a.project,g,entry,s.store)=="" && e.connect_exec(&a.project,g,s.store,s.fallback)=="" && e.connect_exec(&a.project,g,s.fallback,s.output)=="","Literal initializers remain ordered between Inputs and the consumer")
        smoke_expect(e.connect_value(&a.project,g,s.read,0,s.output,0)=="","Read supplies the string consumer")
        for node in g.nodes { if node.kind==.Variable || node.kind==.Assign {
            has_exec,has_then:=false,false
            for socket in node.inputs { if socket.kind==.Execution { has_exec=true } }
            for socket in node.outputs { if socket.kind==.Execution { has_then=true } }
            smoke_expect(has_exec && has_then,"An authored Store has execution input and continuation output")
        } }
        s.store_position=e.node_by_id(g,s.store).position; s.read_position=e.node_by_id(g,s.read).position
        a.selected=s.read; a.selection[s.read]=true
        smoke_expect(os.write_entire_file(e.join_path(a.root,"helpers.odin"),"package main\nimport \"core:fmt\"\nreport :: proc(value:string) { fmt.printf(\"native-variable-result: %s\\n\",value) }\n")==nil,"Variable fixture helper stays local")
    case 1,2: variable_smoke_hover_name(a,s.store)
    case 3: smoke_button(.LEFT,true)
    case 4: smoke_button(.LEFT,false)
    case 5: smoke_key(.LCTRL,true); smoke_key(.A,true)
    case 6: smoke_key(.LCTRL,false); smoke_key(.A,false); smoke_text(a,"worker_path")
    case 7: smoke_key(.RETURN,true)
    case 8: smoke_key(.RETURN,false)
    case 10,11: variable_smoke_hover_blank(a)
    case 12: smoke_button(.LEFT,true)
    case 13: smoke_button(.LEFT,false)
    case 14: smoke_key(.LCTRL,true); smoke_key(.Z,true)
    case 15: smoke_key(.LCTRL,false); smoke_key(.Z,false)
    case 17: smoke_key(.LCTRL,true); smoke_key(.Y,true)
    case 18: smoke_key(.LCTRL,false); smoke_key(.Y,false)
    case 20,21: variable_smoke_hover_name(a,s.read)
    case 22: smoke_button(.LEFT,true)
    case 23: smoke_button(.LEFT,false)
    case 24: smoke_key(.LCTRL,true); smoke_key(.A,true)
    case 25: smoke_key(.LCTRL,false); smoke_key(.A,false); smoke_text(a,"fallback_path")
    case 26: smoke_key(.RETURN,true)
    case 27: smoke_key(.RETURN,false)
    case 29,30: variable_smoke_hover_blank(a)
    case 31: smoke_button(.LEFT,true)
    case 32: smoke_button(.LEFT,false)
    case 33: smoke_key(.LCTRL,true); smoke_key(.Z,true)
    case 34: smoke_key(.LCTRL,false); smoke_key(.Z,false)
    case 36: smoke_key(.LCTRL,true); smoke_key(.Y,true)
    case 37: smoke_key(.LCTRL,false); smoke_key(.Y,false)
    case 39,40:
        n:=e.node_by_id(g,s.fallback); for socket,index in n.inputs { if socket.id==s.initial { r:=node_default_rect(a,g,n,index); smoke_mouse({r.x+r.width/2,r.y+r.height/2}) } }
    case 41: smoke_button(.LEFT,true)
    case 42: smoke_button(.LEFT,false)
    case 43: smoke_key(.LCTRL,true); smoke_key(.A,true)
    case 44: smoke_key(.LCTRL,false); smoke_key(.A,false); smoke_text(a,"stored fallback")
    case 45: smoke_key(.RETURN,true)
    case 46: smoke_key(.RETURN,false)
    case 48,49: variable_smoke_hover_name(a,s.store)
    case 50: smoke_button(.LEFT,true)
    case 51: smoke_button(.LEFT,false)
    case 52: smoke_key(.LCTRL,true); smoke_key(.A,true)
    case 53: smoke_key(.LCTRL,false); smoke_key(.A,false); smoke_text(a,"bad variable")
    case 54: smoke_key(.RETURN,true)
    case 55: smoke_key(.RETURN,false)
    case 57,58: smoke_hover_menu_command(a,.File,"Save")
    case 59: smoke_button(.LEFT,true)
    case 60: smoke_button(.LEFT,false)
    case 63: variable_smoke_reopen(a)
    case 65,66: variable_smoke_hover_name(a,s.store)
    case 67: smoke_button(.LEFT,true)
    case 68: smoke_button(.LEFT,false)
    case 69: smoke_key(.LCTRL,true); smoke_key(.A,true)
    case 70: smoke_key(.LCTRL,false); smoke_key(.A,false); smoke_text(a,"worker_path")
    case 71: smoke_key(.RETURN,true)
    case 72: smoke_key(.RETURN,false)
    case 74,75: variable_smoke_hover_name(a,s.read)
    case 76: smoke_button(.LEFT,true)
    case 77: smoke_button(.LEFT,false)
    case 78: smoke_key(.LCTRL,true); smoke_key(.A,true)
    case 79: smoke_key(.LCTRL,false); smoke_key(.A,false); smoke_text(a,"missing_variable")
    case 80: smoke_key(.RETURN,true)
    case 81: smoke_key(.RETURN,false)
    case 83,84: smoke_hover_menu_command(a,.File,"Save")
    case 85: smoke_button(.LEFT,true)
    case 86: smoke_button(.LEFT,false)
    case 89: variable_smoke_reopen(a)
    case 91,92: variable_smoke_hover_name(a,s.read)
    case 93: smoke_button(.LEFT,true)
    case 94: smoke_button(.LEFT,false)
    case 95: smoke_key(.LCTRL,true); smoke_key(.A,true)
    case 96: smoke_key(.LCTRL,false); smoke_key(.A,false); smoke_text(a,"fallback_path")
    case 97: smoke_key(.RETURN,true)
    case 98: smoke_key(.RETURN,false)
    case 100,101: smoke_hover_menu_command(a,.File,"Save")
    case 102: smoke_button(.LEFT,true)
    case 103: smoke_button(.LEFT,false)
    case 127: start_compiler(a,.Build,true); s.started=true
    }
}

variable_smoke_verify :: proc(a:^Editor,frame:int) -> bool {
    s:=&variable_smoke_state; g:=current_graph(a); if g==nil { return false }
    stored,read:=e.node_by_id(g,s.store),e.node_by_id(g,s.read)
    switch frame {
    case 9:
        smoke_expect(stored.name=="worker_path" && read.name=="worker_path" && read.callee_id==s.store,"Editing the Store name updates the bound Read")
        smoke_expect(variable_card_title(stored)=="Store" && variable_card_title(read)=="Read","Variable names do not replace standardized card titles")
        smoke_expect(stored.position==s.store_position && read.position==s.read_position && !a.grab && !a.moving && a.wire_node==0,"Typing a variable name does not drag the node or start a wire")
        smoke_expect(len(g.links)==4 && read.outputs[0].id==s.read_socket,"Renaming preserves Store execution order, Read value wire and socket identity")
    case 16: smoke_expect(stored.name=="worker_executable" && read.name=="worker_executable" && read.callee_id==s.store,"Undo restores declaration and bound uses together")
    case 19: smoke_expect(stored.name=="worker_path" && read.name=="worker_path","Redo restores the rename")
    case 28: smoke_expect(read.name=="fallback_path" && read.callee_id==s.fallback && read.outputs[0].type_name=="string" && len(g.links)==4,"Editing Read selects another stored variable and preserves its typed wire")
    case 35: smoke_expect(read.name=="worker_path" && read.callee_id==s.store,"Undo restores the previous Read binding")
    case 38: smoke_expect(read.name=="fallback_path" && read.callee_id==s.fallback,"Redo restores the new Read binding")
    case 47:
        initial:=e.socket_by_id(e.node_by_id(g,s.fallback),s.initial,false)
        smoke_expect(initial!=nil && initial.has_default && initial.default_value=="stored fallback" && e.incoming(g,s.fallback,s.initial)==nil,"Store accepts a string typed into its unused initializer field")
    case 56:
        smoke_expect(stored.name=="bad variable" && e.variable_name_error(stored)!="" && !generate_project(a,false),"Invalid Store name remains visible and blocks generation")
        smoke_expect(capture_editor(a,e.join_path(e.metadata_dir(a.root),"store-invalid.png")),"Invalid Store screenshot saved")
    case 61: smoke_expect(!a.dirty,"Save retains an invalid Store draft")
    case 64: smoke_expect(stored.name=="bad variable" && !generate_project(a,false),"Reopening retains the invalid Store draft and its generation failure")
    case 73: smoke_expect(stored.name=="worker_path" && generate_project(a,false),"Correcting the Store name restores valid generation")
    case 82: smoke_expect(read.name=="missing_variable" && !generate_project(a,false),"An unresolved Read name remains visible and blocks generation")
    case 87: smoke_expect(!a.dirty,"Save retains an unresolved Read name")
    case 90: smoke_expect(read.name=="missing_variable" && !generate_project(a,false),"Reopening retains the unresolved Read name and generation failure")
    case 99: smoke_expect(read.name=="fallback_path" && read.callee_id==s.fallback && generate_project(a,false),"Correcting the Read name restores its binding and valid generation")
    case 104: smoke_expect(!a.dirty && capture_editor(a,e.join_path(e.metadata_dir(a.root),"variables.png")),"Named Store/Read cards are saved and captured")
    case 125: smoke_expect(!g.read_only && stored.name=="worker_path" && read.name=="fallback_path" && read.callee_id==s.fallback,"Reopened Store/Read names and bindings remain valid")
    }
    if s.started && a.process_job!=nil && a.process_reported && e.job_done(a.process_job) {
        sync.mutex_lock(&a.process_job.mutex); output:=strings.clone(strings.to_string(a.process_job.output)); sync.mutex_unlock(&a.process_job.mutex)
        if a.process_job.exit_code!=0 { fmt.eprintln(output) }
        smoke_expect(a.process_job.exit_code==0 && strings.contains(output,"native-variable-result: stored fallback"),"Named Store/Read cards compile and consume the stored string default")
        s.done=true; fmt.println("Variable smoke passed: literal Stores in execution order, standardized Store/Read titles, on-card naming, bound-use rename, Read reselection, input focus, preserved wires, undo/redo, invalid draft validation, native save/reopen, compile/run stored string."); return true
    }
    return false
}
