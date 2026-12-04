package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import e "../engine"
import gfx "../desktop"
import ui "../ui"

Operator_Smoke_State :: struct { graph,node,literal,first,second:e.Id, position:e.Vec2, linked,started,done:bool }
operator_smoke_state:Operator_Smoke_State

operator_smoke_center :: proc(r:gfx.Rectangle) -> gfx.Vector2 { return {r.x+r.width/2,r.y+r.height/2} }
operator_smoke_hover_choice :: proc(a:^Editor,label:string) {
    for command in a.ui.commands {
        text,ok:=command.variant.(ui.Command_Text)
        if !ok || text.str!=label { continue }
        smoke_mouse({f32(text.pos[0])+8,f32(text.pos[1])+8}); return
    }
    smoke_expect(false,fmt.tprintf("Operator choice is visible: %s",label))
}
operator_smoke_field_text :: proc(a:^Editor,r:gfx.Rectangle,value:string) -> bool {
    for command in a.ui.commands {
        text,ok:=command.variant.(ui.Command_Text)
        if ok && text.str==value && gfx.contains({f32(text.pos[0]),f32(text.pos[1])},r) { return true }
    }; return false
}
operator_smoke_default_hover :: proc(a:^Editor,index:int) {
    g:=current_graph(a); n:=e.node_by_id(g,operator_smoke_state.node)
    smoke_mouse(operator_smoke_center(node_default_rect(a,g,n,index)))
}
operator_smoke_operation_hover :: proc(a:^Editor) {
    g:=current_graph(a); n:=e.node_by_id(g,operator_smoke_state.node)
    smoke_mouse(operator_smoke_center(node_operator_rect(a,g,n,2)))
}
operator_smoke_type_hover :: proc(a:^Editor,which:int) {
    g:=current_graph(a); n:=e.node_by_id(g,operator_smoke_state.node)
    smoke_mouse(operator_smoke_center(node_operator_rect(a,g,n,which)))
}
operator_smoke_reopen :: proc(a:^Editor) {
    root:=strings.clone(a.root); other:=e.join_path(root,"other-project"); _=os.make_directory_all(other); blank:=e.new_project()
    smoke_expect(e.save_project(other,&blank)=="","Temporary project for reopening stays local")
    smoke_expect(open_project_directory(a,other),"Switch away from saved operator project")
    smoke_expect(open_project_directory(a,root),"Saved operator project reopens")
}

operator_smoke_input :: proc(a:^Editor,frame:int) {
    s:=&operator_smoke_state
    if s.done { return }
    if frame>0 { smoke_mouse(smoke_pointer) }
    g:=current_graph(a)
    switch frame {
    case 0:
        s.graph=e.create_graph(&a.project,"main",".","main"); open_graph(a,s.graph); g=current_graph(a)
        s.node=e.create_node(&a.project,g,.Operator,g.root_scope,{-130,-140},"i32"); s.position=e.node_by_id(g,s.node).position
        s.literal=e.create_node(&a.project,g,.Literal,g.root_scope,{-430,80},"i32"); e.node_by_id(g,s.literal).value="100"
        e.node_by_id(g,e.scope_by_id(g,g.root_scope).entry).position={-430,-140}
        params:=[]e.Parameter{{name="value",type_name="i32"}}
        printer:=e.create_call(&a.project,g,g.root_scope,{220,-140},0,"report",params,nil)
        smoke_expect(e.connect_value(&a.project,g,s.node,0,printer,0)=="","Operator result supplies report input")
        smoke_expect(e.connect_exec(&a.project,g,e.scope_by_id(g,g.root_scope).entry,printer)=="","Report is executed")
        n:=e.node_by_id(g,s.node); s.first=n.inputs[0].id; s.second=n.inputs[1].id
        g.pan={}; g.zoom=1; a.selected=s.node; a.selection[s.node]=true
        smoke_expect(os.write_entire_file(e.join_path(a.root,"helpers.odin"),"package main\nimport \"core:fmt\"\nreport :: proc(value:i32) { fmt.printf(\"native-operator-result: %d\\n\",value) }\n")==nil,"Native operator fixture is local")
    case 1,2: operator_smoke_operation_hover(a)
    case 3: smoke_button(.LEFT,true)
    case 4: smoke_button(.LEFT,false)
    case 6: operator_smoke_hover_choice(a,"Subtract (-)")
    case 7: smoke_button(.LEFT,true)
    case 8: smoke_button(.LEFT,false)
    case 10: operator_smoke_default_hover(a,0)
    case 11: smoke_button(.LEFT,true)
    case 12: smoke_button(.LEFT,false)
    case 13: smoke_key(.LCTRL,true); smoke_key(.A,true)
    case 14: smoke_key(.LCTRL,false); smoke_key(.A,false); smoke_text(a,"50")
    case 15: smoke_key(.RETURN,true)
    case 16: smoke_key(.RETURN,false)
    case 18: operator_smoke_default_hover(a,1)
    case 19: smoke_button(.LEFT,true)
    case 20: smoke_button(.LEFT,false)
    case 21: smoke_key(.LCTRL,true); smoke_key(.A,true)
    case 22: smoke_key(.LCTRL,false); smoke_key(.A,false); smoke_text(a,"8")
    case 23: smoke_key(.RETURN,true)
    case 24: smoke_key(.RETURN,false)
    case 26: smoke_mouse({a.canvas.x+40,a.canvas.y+a.canvas.height-40})
    case 27: smoke_button(.LEFT,true)
    case 28: smoke_button(.LEFT,false)
    case 29: smoke_key(.LCTRL,true); smoke_key(.Z,true)
    case 30: smoke_key(.LCTRL,false); smoke_key(.Z,false)
    case 32: smoke_key(.LCTRL,true); smoke_key(.Y,true)
    case 33: smoke_key(.LCTRL,false); smoke_key(.Y,false)
    case 35: smoke_mouse(smoke_socket(a,g,s.literal,true,0))
    case 36: smoke_button(.LEFT,true)
    case 37: smoke_mouse(smoke_socket(a,g,s.node,false,0))
    case 38: smoke_button(.LEFT,false)
    case 40:
        p:=smoke_socket(a,g,s.literal,true,0); q:=smoke_socket(a,g,s.node,false,0); middle:=(p+q)/2
        smoke_mouse(middle+gfx.Vector2{-30,0})
    case 41: smoke_key(.LCTRL,true); smoke_button(.RIGHT,true)
    case 42:
        p:=smoke_socket(a,g,s.literal,true,0); q:=smoke_socket(a,g,s.node,false,0); smoke_mouse((p+q)/2+gfx.Vector2{30,0})
    case 43: smoke_button(.RIGHT,false); smoke_key(.LCTRL,false)
    case 45: operator_smoke_operation_hover(a)
    case 46: smoke_button(.LEFT,true)
    case 47: smoke_button(.LEFT,false)
    case 49: operator_smoke_hover_choice(a,"Negate (-)")
    case 50: smoke_button(.LEFT,true)
    case 51: smoke_button(.LEFT,false)
    case 53: smoke_mouse({a.canvas.x+40,a.canvas.y+a.canvas.height-40})
    case 54: smoke_button(.LEFT,true)
    case 55: smoke_button(.LEFT,false)
    case 56: smoke_key(.LCTRL,true); smoke_key(.Z,true)
    case 57: smoke_key(.LCTRL,false); smoke_key(.Z,false)
    case 58,59: smoke_hover_menu_command(a,.File,"Save")
    case 60: smoke_button(.LEFT,true)
    case 61: smoke_button(.LEFT,false)
    case 64: operator_smoke_reopen(a)
    case 69,70: operator_smoke_default_hover(a,0)
    case 71: smoke_button(.LEFT,true)
    case 72: smoke_button(.LEFT,false)
    case 73: smoke_key(.LCTRL,true); smoke_key(.A,true)
    case 74: smoke_key(.LCTRL,false); smoke_key(.A,false); smoke_text(a,"xyz")
    case 75: smoke_key(.RETURN,true)
    case 76: smoke_key(.RETURN,false)
    case 79,80: smoke_hover_menu_command(a,.File,"Save")
    case 81: smoke_button(.LEFT,true)
    case 82: smoke_button(.LEFT,false)
    case 85: operator_smoke_reopen(a)
    case 87,88: operator_smoke_default_hover(a,0)
    case 89: smoke_button(.LEFT,true)
    case 90: smoke_button(.LEFT,false)
    case 91: smoke_key(.LCTRL,true); smoke_key(.A,true)
    case 92: smoke_key(.LCTRL,false); smoke_key(.A,false); smoke_text(a,"50")
    case 93: smoke_key(.RETURN,true)
    case 94: smoke_key(.RETURN,false)
    case 96: operator_smoke_type_hover(a,0)
    case 97: smoke_button(.LEFT,true)
    case 98: smoke_button(.LEFT,false)
    case 100: operator_smoke_hover_choice(a,"f64 / Float Math")
    case 101: smoke_button(.LEFT,true)
    case 102: smoke_button(.LEFT,false)
    case 104: operator_smoke_operation_hover(a)
    case 105: smoke_button(.LEFT,true)
    case 106: smoke_button(.LEFT,false)
    case 107: operator_smoke_hover_choice(a,"Square Root")
    case 108: smoke_button(.LEFT,true)
    case 109: smoke_button(.LEFT,false)
    case 110,111: operator_smoke_type_hover(a,0)
    case 112: smoke_button(.LEFT,true)
    case 113: smoke_button(.LEFT,false)
    case 114: operator_smoke_hover_choice(a,"i32 / Integer Math")
    case 115: smoke_button(.LEFT,true)
    case 116: smoke_button(.LEFT,false)
    case 117,118: operator_smoke_operation_hover(a)
    case 119: smoke_button(.LEFT,true)
    case 120: smoke_button(.LEFT,false)
    case 121: operator_smoke_hover_choice(a,"Subtract (-)")
    case 122: smoke_button(.LEFT,true)
    case 123: smoke_button(.LEFT,false)
    case 125,126: smoke_hover_menu_command(a,.File,"Save")
    case 127: smoke_button(.LEFT,true)
    case 128: smoke_button(.LEFT,false)
    case 131:
        start_compiler(a,.Build,true); s.started=true
    }
}

operator_smoke_verify :: proc(a:^Editor,frame:int) -> bool {
    s:=&operator_smoke_state; g:=current_graph(a); if g==nil { return false }; n:=e.node_by_id(g,s.node)
    switch frame {
    case 5: smoke_expect(a.popup==.OperatorOperation,"On-card operation dropdown opens")
    case 9: smoke_expect(a.popup==.None && n.operation=="subtract","Native operation choice applies to the node")
    case 17: smoke_expect(n.inputs[0].has_default && n.inputs[0].default_value=="50","First unused input is editable on the card")
    case 25:
        smoke_expect(n.inputs[1].has_default && n.inputs[1].default_value=="8","Second unused input is editable on the card")
        smoke_expect(n.position==s.position && !a.grab && !a.moving && a.wire_node==0,"Typing into a socket value does not move the node or start a wire")
    case 31: smoke_expect(n.inputs[1].default_value=="0","Ctrl+Z restores the previous socket value")
    case 34: smoke_expect(n.inputs[1].default_value=="8","Ctrl+Y restores the typed socket value")
    case 39:
        smoke_expect(e.incoming(g,s.node,s.first)!=nil && n.inputs[0].default_value=="50","Connecting a native wire preserves its default")
        smoke_expect(!operator_smoke_field_text(a,node_default_rect(a,g,n,0),"50"),"Linked inputs hide their text fields")
    case 44:
        smoke_expect(e.incoming(g,s.node,s.first)==nil && n.inputs[0].default_value=="50","Native wire cut preserves the default value")
        smoke_expect(operator_smoke_field_text(a,node_default_rect(a,g,n,0),"50"),"Unlinking reveals the retained value field")
    case 52: smoke_expect(n.operation=="negate" && len(n.inputs)==1,"Unary dropdown choice removes the second socket")
    case 58: smoke_expect(n.operation=="subtract" && len(n.inputs)==2 && n.inputs[0].id==s.first && n.inputs[1].default_value=="8","Undo restores the full previous operator configuration")
    case 62:
        if a.dirty { fmt.eprintln("Operator Save status:",a.status,"mouse:",gfx.mouse_position(),"focus:",a.ui.focus_id); _=capture_editor(a,e.join_path(e.metadata_dir(a.root),"operator-save-failure.png")) }
        smoke_expect(!a.dirty,"Native Save button persists socket values")
    case 65:
        smoke_expect(g.id==s.graph && n!=nil && n.operation=="subtract" && n.inputs[0].default_value=="50" && n.inputs[1].default_value=="8","Reopening preserves operator type, operation, and operand fields")
        smoke_expect(capture_editor(a,e.join_path(e.metadata_dir(a.root),"operators.png")),"Operator screenshot saved")
    case 77:
        smoke_expect(n.inputs[0].has_default && n.inputs[0].default_value=="xyz","Invalid native edits keep the visible draft as the stored value")
        smoke_expect(!generate_project(a,false) && len(a.diagnostics)>0,"Invalid native edits block generation instead of using an old value")
        smoke_expect(capture_editor(a,e.join_path(e.metadata_dir(a.root),"operators-invalid.png")),"Invalid input screenshot saved")
    case 83: smoke_expect(!a.dirty,"Native Save retains an invalid unfinished draft")
    case 86: smoke_expect(n.inputs[0].default_value=="xyz" && !generate_project(a,false),"Reopening retains the visible invalid draft and validation failure")
    case 95: smoke_expect(n.inputs[0].default_value=="50" && generate_project(a,false),"Correcting an invalid native draft restores valid generation")
    case 99: smoke_expect(a.popup==.OperatorType,"On-card input type dropdown opens")
    case 103: smoke_expect(n.type_name=="f64" && n.inputs[0].type_name=="f64" && n.outputs[0].type_name=="f64","Type dropdown changes the mathematical family and socket types")
    case 110: smoke_expect(n.operation=="sqrt" && len(n.inputs)==1 && n.outputs[0].type_name=="f64","Float Math dropdown exposes floating point functions and unary inputs")
    case 117: smoke_expect(n.type_name=="i32" && n.outputs[0].type_name=="i32","Type dropdown restores the integer mathematical family")
    case 124: smoke_expect(n.operation=="subtract" && len(n.inputs)==2 && n.inputs[0].default_value=="50" && n.inputs[1].default_value=="8","Returning to Integer Math restores the stored operands")
    case 129: smoke_expect(!a.dirty && capture_editor(a,e.join_path(e.metadata_dir(a.root),"operators.png")),"Final operator configuration is saved and captured")
    }
    if s.started && a.process_job!=nil && a.process_reported && e.job_done(a.process_job) {
        sync.mutex_lock(&a.process_job.mutex); output:=strings.clone(strings.to_string(a.process_job.output)); sync.mutex_unlock(&a.process_job.mutex)
        if a.process_job.exit_code!=0 { fmt.eprintln(output) }
        smoke_expect(a.process_job.exit_code==0 && strings.contains(output,"native-operator-result: 42"),"Operator authored through dropdown and value fields compiles and returns 42")
        s.done=true; fmt.println("Operator smoke passed: on-card type/operation menus, default editing, input focus, undo/redo, connected-field hiding, unlink restoration, socket arity, invalid draft validation, native save/reopen, compile/run => 42."); return true
    }
    return false
}
