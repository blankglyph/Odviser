package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import e "../engine"
import ui "../ui"

Literals_Smoke :: struct { paths,escapes,quoted,character,socket:e.Id, links,next_frame,finish_frame:int, started,finishing,done:bool }
literals_smoke_state:Literals_Smoke

literals_smoke_focus :: proc(a:^Editor,graph,id:e.Id) {
    open_graph(a,graph); graph_sidebar_set_open(a,false); focus_flow_node(a,id); a.framed=true
}
literals_smoke_field :: proc(a:^Editor,id:e.Id) {
    g:=current_graph(a)
    smoke_expect(g!=nil,"Literal field has an active graph")
    n:=e.node_by_id(g,id)
    smoke_expect(n!=nil,"Active graph contains the literal field")
    r:=string_value_rect(a,g,n)
    smoke_mouse({r.x+r.width/2,r.y+r.height/2})
}
literals_smoke_blank :: proc(a:^Editor) { smoke_mouse({a.canvas.x+20,a.canvas.y+a.canvas.height-20}) }
literals_smoke_input :: proc(a:^Editor,frame:int) {
    s:=&literals_smoke_state; if s.done { return }; if frame>0 { smoke_mouse(smoke_pointer) }
    step:=s.next_frame
    if step==54 {
        // The index job restores the saved tab when it publishes its catalog.
        if a.workspace_to_restore!=nil { return }
        literals_smoke_focus(a,s.escapes,s.character)
    }
    s.next_frame+=1
    switch step {
    case 0:
        a.project=e.literals_demo_project()
        for &g in a.project.graphs {
            if g.name=="inspect_paths" { s.paths=g.id; s.links=len(g.links); for &n in g.nodes { if e.string_node(&n) && strings.has_prefix(n.literal_source,"\"") { s.quoted=n.id; s.socket=n.outputs[0].id; break } } }
            if g.name=="inspect_escapes" { s.escapes=g.id; for &n in g.nodes { if e.character_node(&n) && n.value=="'\\n'" { s.character=n.id; break } } }
        }
        smoke_expect(s.quoted!=0 && s.character!=0,"Literals smoke contains quoted and Character nodes")
        smoke_expect(os.write_entire_file(e.join_path(a.root,"helpers.odin"),e.LITERALS_DEMO_HELPERS)==nil,"Literal verification helpers stay local")
        literals_smoke_focus(a,s.paths,s.quoted); a.dirty=true
    case 2,3,8,9: operator_smoke_hover_choice(a,"Odin literal spelling")
    case 4,10,16,24,36,44,57,69: smoke_button(.LEFT,true)
    case 5,11,17,25,37,45,58,70: smoke_button(.LEFT,false)
    case 14,15,34,35: literals_smoke_field(a,s.quoted)
    case 18,38,59: smoke_key(.LCTRL,true); smoke_key(.A,true)
    case 19: smoke_key(.LCTRL,false); smoke_key(.A,false); smoke_text(a,"\"\\q\"")
    case 20,40,61: smoke_key(.RETURN,true)
    case 21,41,62: smoke_key(.RETURN,false)
    case 22,23,42,43: literals_smoke_blank(a)
    case 26: smoke_key(.LCTRL,true); smoke_key(.Z,true)
    case 27: smoke_key(.LCTRL,false); smoke_key(.Z,false)
    case 29: smoke_key(.LCTRL,true); smoke_key(.Y,true)
    case 30: smoke_key(.LCTRL,false); smoke_key(.Y,false)
    case 39:
        smoke_key(.LCTRL,false); smoke_key(.A,false)
        smoke_text(a,e.cat("`","C:\\Windows\\notepad.exe","`"))
    case 48,49: smoke_hover_menu_command(a,.File,"Save")
    case 50: smoke_button(.LEFT,true)
    case 51: smoke_button(.LEFT,false)
    case 53:
        root:=strings.clone(a.root); other:=e.join_path(root,"other"); blank:=e.new_project()
        smoke_expect(e.save_project(other,&blank)=="","Literals reopen fixture stays local")
        smoke_expect(open_project_directory(a,other) && open_project_directory(a,root),"Literal source spelling saves and reopens")
    case 55,56: literals_smoke_field(a,s.character)
    case 60: smoke_key(.LCTRL,false); smoke_key(.A,false); smoke_text(a,"'\\x0A'")
    case 63,64: literals_smoke_blank(a)
    case 65: smoke_button(.LEFT,true)
    case 66: smoke_button(.LEFT,false)
    case 67,68: smoke_hover_menu_command(a,.File,"Save")
    case 73: start_compiler(a,.Build,true); s.started=true
    }
}

literals_smoke_verify :: proc(a:^Editor,frame:int) -> bool {
    s:=&literals_smoke_state; if s.done { return false }
    paths:=e.graph_by_id(&a.project,s.paths); quoted:=e.node_by_id(paths,s.quoted)
    step:=s.next_frame-1
    switch step {
    case 6: smoke_expect(!quoted.literal_source_mode && quoted.value=="C:\\Windows\\notepad.exe","Native spelling checkbox exposes the decoded value")
    case 12: smoke_expect(quoted.literal_source_mode && strings.has_prefix(quoted.literal_source,"\""),"Native spelling checkbox restores a quoted literal")
    case 21,31: smoke_expect(quoted.literal_source=="\"\\q\"" && !generate_project(a,false),"Native invalid escape remains visible and blocks generation")
    case 28: smoke_expect(quoted.literal_source!="\"\\q\"" && generate_project(a,false),"Native Undo restores the valid literal")
    case 41: smoke_expect(quoted.literal_source==e.cat("`","C:\\Windows\\notepad.exe","`") && generate_project(a,false),"Native source field accepts a raw literal and restores valid generation")
    case 52: smoke_expect(!a.dirty,"Native Save persists literal spelling")
    case 54:
        smoke_expect(quoted.outputs[0].id==s.socket && len(paths.links)==s.links && quoted.value=="C:\\Windows\\notepad.exe","Reopen preserves string bytes and fan-out wires")
        smoke_expect(quoted.literal_source==e.cat("`","C:\\Windows\\notepad.exe","`"),"Raw source spelling survives reopen")
    case 62:
        g:=e.graph_by_id(&a.project,s.escapes)
        if e.node_by_id(g,s.character).value!="'\\x0A'" { fmt.eprintln("Character draft:",e.node_by_id(g,s.character).value,"focus:",a.ui.focus_id,"hover:",a.node_control_hover); _=capture_editor(a,e.join_path(e.metadata_dir(a.root),"character-failure.png")) }
        smoke_expect(e.node_by_id(g,s.character).value=="'\\x0A'","Native Character field edits an escaped code point")
        for &n in g.nodes { if e.string_node(&n) { smoke_expect(len(n.value)==23 && n.value[21]==255 && n.value[22]==255,"Reopen preserves embedded NUL and non-UTF8 escape bytes") } }
    case 71: smoke_expect(!a.dirty,"Native Character Save completes")
    }
    if s.finishing && frame>=s.finish_frame+2 {
        smoke_expect(capture_editor(a,e.join_path(e.metadata_dir(a.root),"literals.png")),"Literals screenshot stays local")
        s.done=true
        fmt.println("Literals smoke passed: native spelling mode, invalid escape drafts, Undo/Redo, raw-string editing, Character editing, Save/reopen with exact bytes and wires, generated compile/run and all runtime checks.")
        return true
    }
    if !s.finishing && s.started && step>75 && a.process_job!=nil && a.process_reported && e.job_done(a.process_job) {
        sync.mutex_lock(&a.process_job.mutex); output:=strings.clone(strings.to_string(a.process_job.output)); sync.mutex_unlock(&a.process_job.mutex)
        if a.process_job.exit_code!=0 { fmt.eprintln(output) }
        smoke_expect(a.process_job.exit_code==0 && strings.contains(output,"all string and character literal checks passed"),"Native literal edits generate a program that compiles and passes every runtime assertion")
        literals_smoke_focus(a,s.paths,s.quoted); frame_graph(a,false); s.finishing=true; s.finish_frame=frame
    }
    return false
}
