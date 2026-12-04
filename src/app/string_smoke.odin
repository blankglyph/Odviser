package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import e "../engine"
import gfx "../desktop"
import ui "../ui"

String_Smoke_State :: struct {
    graph,literal,consumer,source_literal,output:e.Id,
    position:e.Vec2,
    started,done:bool,
}
string_smoke_state:String_Smoke_State
STRING_SMOKE_VALUE :: "native \"quoted\" \\ path"

string_smoke_hover_value :: proc(a:^Editor) {
    g:=current_graph(a); n:=e.node_by_id(g,string_smoke_state.literal); r:=string_value_rect(a,g,n)
    smoke_mouse({r.x+r.width/2,r.y+r.height/2})
}
string_smoke_hover_blank :: proc(a:^Editor) { smoke_mouse({a.canvas.x+35,a.canvas.y+a.canvas.height-35}) }
string_smoke_reopen :: proc(a:^Editor) {
    root:=strings.clone(a.root); other:=e.join_path(root,"other-project"); _=os.make_directory_all(other); blank:=e.new_project()
    smoke_expect(e.save_project(other,&blank)=="","Temporary String project stays local")
    smoke_expect(open_project_directory(a,other),"Switch away from the saved String project")
    smoke_expect(open_project_directory(a,root),"Reopen the saved String value")
}
string_smoke_source_view :: proc(a:^Editor) {
    catalog:=e.build_catalog(e.absolute_path("tests/fixtures/strings"),&e.Config{target="windows_amd64"})
    entry:^e.Catalog_Entry
    for &item in catalog.entries { if item.kind==.Procedure && item.name=="prefilled" { entry=&item; break } }
    smoke_expect(entry!=nil,"Local fixture contains a source string")
    a.view=e.body_projection(entry,&catalog); a.viewing=true; a.view_mode=.VisualCode; a.view_key=""; a.body_entry_key=""; a.scope=a.view.root_scope
    g:=current_graph(a); g.pan={}; g.zoom=1; a.selected=0; clear(&a.selection); a.inspect_id=0
    for &n in g.nodes {
        if e.string_node(&n) { string_smoke_state.source_literal=n.id; n.position={-120,-80}; a.selected=n.id; a.selection[n.id]=true }
        else if n.kind==.Entry { n.position={-400,-80} }
        else { n.position={180,-80} }
    }
    smoke_expect(string_smoke_state.source_literal!=0,"Source literal projects to a String node")
}

string_smoke_input :: proc(a:^Editor,frame:int) {
    s:=&string_smoke_state; if s.done { return }; if frame>0 { smoke_mouse(smoke_pointer) }
    g:=current_graph(a)
    switch frame {
    case 0:
        s.graph=e.create_graph(&a.project,"main",".","main"); open_graph(a,s.graph); g=current_graph(a)
        s.literal=e.create_node(&a.project,g,.Literal,g.root_scope,{-200,-160},"string"); s.position=e.node_by_id(g,s.literal).position; s.output=e.node_by_id(g,s.literal).outputs[0].id
        s.consumer=e.create_call(&a.project,g,g.root_scope,{60,-160},0,"report",[]e.Parameter{{name="value",type_name="string"}},nil)
        entry:=e.scope_by_id(g,g.root_scope).entry; e.node_by_id(g,entry).position={-450,-160}
        smoke_expect(e.connect_exec(&a.project,g,entry,s.consumer)=="","Execution goes directly to the String consumer")
        smoke_expect(e.connect_value(&a.project,g,s.literal,0,s.consumer,0)=="","String output supplies a typed procedure input")
        g.pan={}; g.zoom=1; a.selected=s.literal; a.selection[s.literal]=true
        helper:=e.cat("package main\nimport \"core:fmt\"\nreport :: proc(value:string) { if value != ",fmt.aprintf("%q",STRING_SMOKE_VALUE)," { panic(\"String value changed\") }; fmt.println(\"native-string-result-ok\") }\n")
        smoke_expect(os.write_entire_file(e.join_path(a.root,"helpers.odin"),helper)==nil,"Native String helper stays local")
    case 1,2: string_smoke_hover_value(a)
    case 3: smoke_button(.LEFT,true)
    case 4: smoke_button(.LEFT,false)
    case 5: smoke_key(.LCTRL,true); smoke_key(.A,true)
    case 6: smoke_key(.LCTRL,false); smoke_key(.A,false); smoke_text(a,STRING_SMOKE_VALUE)
    case 7: smoke_key(.RETURN,true)
    case 8: smoke_key(.RETURN,false)
    case 10,11: string_smoke_hover_blank(a)
    case 12: smoke_button(.LEFT,true)
    case 13: smoke_button(.LEFT,false)
    case 14: smoke_key(.LCTRL,true); smoke_key(.Z,true)
    case 15: smoke_key(.LCTRL,false); smoke_key(.Z,false)
    case 17: smoke_key(.LCTRL,true); smoke_key(.Y,true)
    case 18: smoke_key(.LCTRL,false); smoke_key(.Y,false)
    case 20,21: string_smoke_hover_value(a)
    case 22: smoke_button(.LEFT,true)
    case 23: smoke_button(.LEFT,false)
    case 24: smoke_key(.LCTRL,true); smoke_key(.A,true)
    case 25: smoke_key(.LCTRL,false); smoke_key(.A,false)
    case 26: smoke_key(.BACKSPACE,true)
    case 27: smoke_key(.BACKSPACE,false)
    case 28: smoke_key(.RETURN,true)
    case 29: smoke_key(.RETURN,false)
    case 31,32: string_smoke_hover_blank(a)
    case 33: smoke_button(.LEFT,true)
    case 34: smoke_button(.LEFT,false)
    case 35: smoke_key(.LCTRL,true); smoke_key(.Z,true)
    case 36: smoke_key(.LCTRL,false); smoke_key(.Z,false)
    case 38: smoke_key(.LCTRL,true); smoke_key(.Y,true)
    case 39: smoke_key(.LCTRL,false); smoke_key(.Y,false)
    case 41,42: string_smoke_hover_value(a)
    case 43: smoke_button(.LEFT,true)
    case 44: smoke_button(.LEFT,false)
    case 45: smoke_text(a,STRING_SMOKE_VALUE)
    case 46: smoke_key(.RETURN,true)
    case 47: smoke_key(.RETURN,false)
    case 49,50: smoke_hover_menu_command(a,.File,"Save")
    case 51: smoke_button(.LEFT,true)
    case 52: smoke_button(.LEFT,false)
    case 55: string_smoke_reopen(a)
    case 58: string_smoke_source_view(a)
    case 63:
        a.viewing=false; a.view_key=""; open_graph(a,s.graph); g=current_graph(a); g.pan={}; g.zoom=1; a.selected=s.literal; a.selection[s.literal]=true
    case 65,66: smoke_hover_menu_command(a,.File,"Save")
    case 67: smoke_button(.LEFT,true)
    case 68: smoke_button(.LEFT,false)
    case 71: string_smoke_reopen(a)
    case 73: string_smoke_hover_blank(a)
    case 74: smoke_button(.MIDDLE,true)
    case 75,76: smoke_mouse(smoke_pointer+gfx.Vector2{23,11})
    case 77: smoke_button(.MIDDLE,false); gfx.scroll_event(1)
    case 78:
        card:=node_rect(a,g,e.node_by_id(g,s.literal))
        smoke_mouse({card.x+20,card.y+12}); smoke_button(.LEFT,true)
    case 79,80: smoke_mouse(smoke_pointer+gfx.Vector2{-14,9})
    case 81: smoke_button(.LEFT,false)
    case 82: start_compiler(a,.Build,true); s.started=true
    }
}

string_smoke_verify :: proc(a:^Editor,frame:int) -> bool {
    s:=&string_smoke_state; g:=current_graph(a); if g==nil { return false }; n:=e.node_by_id(g,s.literal)
    switch frame {
    case 0: smoke_expect(e.string_node(n) && n.name=="String" && n.value=="" && len(n.inputs)==0 && n.outputs[0].type_name=="string","String starts empty with a standardized title and typed output")
    case 9:
        smoke_expect(n.value==STRING_SMOKE_VALUE,"String field stores quotation marks and backslashes as raw text")
        smoke_expect(n.position==s.position && !a.grab && !a.moving && a.wire_node==0,"Typing String text does not move the node or start a wire")
        smoke_expect(n.outputs[0].id==s.output && len(g.links)==2,"String editing preserves its output socket and both wires")
    case 16: smoke_expect(n.value=="","Undo restores an empty String value")
    case 19: smoke_expect(n.value==STRING_SMOKE_VALUE,"Redo restores the raw String value")
    case 30: smoke_expect(n.value=="" && generate_project(a,false),"Deleting all String text produces a valid empty string")
    case 37: smoke_expect(n.value==STRING_SMOKE_VALUE,"Undo restores the String after deleting its text")
    case 40: smoke_expect(n.value=="","Redo restores the intentionally empty String")
    case 48: smoke_expect(n.value==STRING_SMOKE_VALUE,"An empty String can be edited again")
    case 53: smoke_expect(!a.dirty,"Save persists a String edited on its card")
    case 56: smoke_expect(n!=nil && n.value==STRING_SMOKE_VALUE && n.outputs[0].id==s.output && len(g.links)==2,"Reopening preserves String text and typed wires")
    case 61:
        source:=e.node_by_id(g,s.source_literal)
        smoke_expect(g.read_only && e.string_node(source) && source.name=="String" && source.value=="source \"quoted\" \\ path","A source String field is populated with the decoded code value")
        smoke_expect(capture_editor(a,e.join_path(e.metadata_dir(a.root),"source-string.png")),"Source String field screenshot saved")
    case 69: smoke_expect(!a.dirty,"Save retains the authored String after inspecting source")
    case 72:
        smoke_expect(!g.read_only && n!=nil && n.value==STRING_SMOKE_VALUE,"The authored String reopens after source inspection")
        smoke_expect(capture_editor(a,e.join_path(e.metadata_dir(a.root),"strings.png")),"Authored String field screenshot saved")
    case 75,76,77,79,80:
        expected:=widget_rect(string_value_rect(a,g,n))
        aligned:=false
        for command in a.ui.commands {
            text,ok:=command.variant.(ui.Command_Text)
            if ok && text.str==STRING_SMOKE_VALUE && command.clip==expected { aligned=true; break }
        }
        smoke_expect(aligned,fmt.tprintf("String field must be drawn inside its current card during pan, zoom and drag (frame %d)",frame))
        if frame==80 { smoke_expect(a.moving && n.position!=s.position,"Alignment checked during a live node drag") }
    }
    if s.started && a.process_job!=nil && a.process_reported && e.job_done(a.process_job) {
        sync.mutex_lock(&a.process_job.mutex); output:=strings.clone(strings.to_string(a.process_job.output)); sync.mutex_unlock(&a.process_job.mutex)
        if a.process_job.exit_code!=0 { fmt.eprintln(output) }
        smoke_expect(a.process_job.exit_code==0 && strings.contains(output,"native-string-result-ok"),"String authored through its text field compiles and reaches the consumer unchanged")
        s.done=true; fmt.println("String smoke passed: standardized title, raw text field, typed output, empty value, input focus, preserved wires, undo/redo, native save/reopen, decoded source value, compile/run unchanged text."); return true
    }
    return false
}
