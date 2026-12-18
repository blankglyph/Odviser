package main

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"
import e "../engine"
import gfx "../desktop"
import ui "../ui"

Interaction_Smoke :: struct { graph,literal,call,old_print,authored,ret,new_call,new_print,popup_operator:e.Id, count:int, position,pan:e.Vec2, zoom:f32, popups_done:bool }
smoke_pointer:gfx.Vector2
smoke_expect :: proc(ok:bool,message:string) { if !ok { fmt.eprintln("Interaction smoke failed:",message); os.exit(3) } }
smoke_key :: proc(key:gfx.KeyboardKey,down:bool) { gfx.key_event(key,down) }
smoke_mouse :: proc(p:gfx.Vector2) { smoke_pointer=p; gfx.pointer_event(p) }
smoke_button :: proc(button:gfx.MouseButton,down:bool,clicks:u8=1) { gfx.button_event(button,down,clicks) }
smoke_open_explorer_row :: proc() {
    smoke_key(.LALT,true)
    smoke_button(.LEFT,true)
    smoke_key(.LALT,false)
}
smoke_text :: proc(_: ^Editor,text:string) { gfx.text_event(text) }
smoke_socket :: proc(a:^Editor,g:^e.Graph,node:e.Id,output:bool,index:int) -> gfx.Vector2 { n:=e.node_by_id(g,node); list:=n.inputs[:]; if output { list=n.outputs[:] }; return socket_position(a,g,n,list[index].id,output) }
smoke_hover_view_radio :: proc(a:^Editor,mode:View_Mode) {
    labels:=[View_Mode]string{.VisualCode="Visual Code",.Relationships="Relationships",.Source="Source"}
    smoke_hover_graph_header(a,labels[mode])
}
smoke_hover_graph_header :: proc(a:^Editor,label:string) {
    header:=ui.get_container(&a.ui,"Graph tabs")
    for command in a.ui.commands {
        text,ok:=command.variant.(ui.Command_Text)
        if !ok || text.str!=label { continue }
        position:=gfx.Vector2{f32(text.pos[0])+8,f32(text.pos[1])+8}
        if position.x<f32(header.rect.x) || position.x>=f32(header.rect.x+header.rect.w) || position.y<f32(header.rect.y) || position.y>=f32(header.rect.y+header.rect.h) { continue }
        smoke_mouse(position)
        return
    }
    smoke_expect(false,fmt.tprintf("Graph-header button is visible: %s",label))
}
smoke_hover_popup_choice :: proc(a:^Editor,label:string) {
    cnt:=ui.get_container(&a.ui,popup_title(a.popup))
    for command in a.ui.commands {
        text,ok:=command.variant.(ui.Command_Text)
        if !ok || text.str!=label { continue }
        position:=gfx.Vector2{f32(text.pos[0])+8,f32(text.pos[1])+8}
        if position.x<f32(cnt.body.x) || position.x>=f32(cnt.body.x+cnt.body.w) || position.y<f32(cnt.body.y) || position.y>=f32(cnt.body.y+cnt.body.h) { continue }
        smoke_mouse(position); return
    }
    smoke_expect(false,fmt.tprintf("Popup choice is visible: %s",label))
}
// The first frame clicks the category; the next locates the rendered menu item.
smoke_hover_menu_command :: proc(a:^Editor,category:Menu_Category,label:string) {
    if a.popup!=.MainMenu || a.main_menu.category!=category {
        tab:=a.main_menu.anchors[category]
        smoke_mouse({f32(tab.x+tab.w/2),f32(tab.y+tab.h/2)})
        smoke_button(.LEFT,true); smoke_button(.LEFT,false)
        return
    }
    smoke_hover_popup_choice(a,label)
}

smoke_input :: proc(a:^Editor,frame:int) {
    // Reapply the scripted position after native events have been polled.
    if frame>3 { smoke_mouse(smoke_pointer) }
    s:=&a.smoke_state; g:=current_graph(a)
    switch frame {
    case 3:
        smoke_expect(g!=nil,"Demo graph loaded"); s.graph=g.id; s.count=len(g.nodes)
        for n in g.nodes { if n.kind==.Literal { s.literal=n.id; s.position=n.position }; if n.kind==.Call { if n.callee_id!=0 { s.call=n.id } else { s.old_print=n.id } } }
        n:=e.node_by_id(g,s.literal); r:=node_rect(a,g,n); smoke_mouse({r.x+30,r.y+14}); smoke_button(.LEFT,true)
    case 4: smoke_button(.LEFT,false)
    case 10: smoke_key(.G,true)
    case 11: smoke_key(.G,false); p:=gfx.mouse_position(); smoke_mouse(p+gfx.Vector2{60,20})
    case 12: smoke_key(.ESCAPE,true)
    case 13: smoke_key(.ESCAPE,false)
    case 17: smoke_key(.LSHIFT,true); smoke_key(.D,true)
    case 18: smoke_key(.LSHIFT,false); smoke_key(.D,false)
    case 22: smoke_key(.LCTRL,true); smoke_key(.Z,true)
    case 23: smoke_key(.LCTRL,false); smoke_key(.Z,false)
    case 27: smoke_key(.LCTRL,true); smoke_key(.Y,true)
    case 28: smoke_key(.LCTRL,false); smoke_key(.Y,false)
    case 30: n:=&g.nodes[len(g.nodes)-1]; r:=node_rect(a,g,n); smoke_mouse({r.x+30,r.y+14}); smoke_button(.LEFT,true)
    case 31: smoke_button(.LEFT,false)
    case 32: smoke_key(.DELETE,true)
    case 33: smoke_key(.DELETE,false)
    case 34:
        node:=e.node_by_id(g,s.call); r:=node_rect(a,g,node)
        s.position=node.position
        smoke_mouse({r.x+30,r.y+14}); smoke_button(.LEFT,true)
    case 35: smoke_mouse(smoke_pointer+gfx.Vector2{12,8})
    case 36: smoke_button(.LEFT,false)
    case 37: r:=node_rect(a,g,e.node_by_id(g,s.call)); smoke_mouse({r.x+30,r.y+14}); smoke_button(.LEFT,true)
    case 38,40: smoke_button(.LEFT,false)
    case 39: smoke_button(.LEFT,true,2)
    case 44: smoke_key(.TAB,true)
    case 45: smoke_key(.TAB,false)
    case 49: smoke_key(.F3,true)
    case 50: smoke_key(.F3,false)
    case 54: smoke_key(.ESCAPE,true)
    case 55: smoke_key(.ESCAPE,false)
    case 59: s.pan=g.pan; smoke_mouse({a.canvas.x+a.canvas.width/2,a.canvas.y+a.canvas.height/2}); smoke_button(.MIDDLE,true)
    case 60: smoke_mouse(gfx.mouse_position()+gfx.Vector2{35,25})
    case 61: smoke_button(.MIDDLE,false)
    case 65: s.zoom=g.zoom; gfx.scroll_event(1)
    case 69: smoke_key(.HOME,true)
    case 70: smoke_key(.HOME,false)
    case 75: smoke_key(.LSHIFT,true); smoke_key(.A,true)
    case 76: smoke_key(.LSHIFT,false); smoke_key(.A,false)
    case 78,79: smoke_hover_popup_choice(a,"Literal")
    case 80: smoke_button(.LEFT,true)
    case 81: smoke_button(.LEFT,false)
    case 85: smoke_mouse({a.canvas.x+a.canvas.width/2,a.canvas.y+120}); smoke_key(.DELETE,true)
    case 86: smoke_key(.DELETE,false)
    case 92,93: smoke_hover_menu_command(a,.Build,"Run")
    case 95: smoke_button(.LEFT,true)
    case 96: smoke_button(.LEFT,false)
    case 106,107: smoke_hover_menu_command(a,.File,"New procedure…")
    case 108: smoke_button(.LEFT,true)
    case 109: smoke_button(.LEFT,false)
    case 110: smoke_mouse({690,232})
    case 112: smoke_button(.LEFT,true)
    case 113: smoke_button(.LEFT,false); smoke_text(a,"x:i32")
    case 115: smoke_mouse({690,284})
    case 116: smoke_button(.LEFT,true)
    case 117: smoke_button(.LEFT,false); smoke_text(a,"result:i32")
    case 119: smoke_mouse({660,417})
    case 120: smoke_button(.LEFT,true)
    case 121: smoke_button(.LEFT,false)
    case 125: smoke_mouse({a.canvas.x+a.canvas.width-200,a.canvas.y+120})
    case 126: smoke_key(.F3,true)
    case 127: smoke_key(.F3,false)
    case 128,129: smoke_hover_popup_choice(a,"Return")
    case 130: smoke_button(.LEFT,true)
    case 131: smoke_button(.LEFT,false)
    case 134: entry:=e.scope_by_id(g,g.root_scope).entry; smoke_mouse(smoke_socket(a,g,entry,true,1)); smoke_button(.LEFT,true)
    case 135: smoke_mouse(smoke_socket(a,g,s.ret,false,1))
    case 136: smoke_button(.LEFT,false)
    case 137: entry:=e.scope_by_id(g,g.root_scope).entry; smoke_mouse(smoke_socket(a,g,entry,true,0)); smoke_button(.LEFT,true)
    case 138: smoke_mouse(smoke_socket(a,g,s.ret,false,0))
    case 139: smoke_button(.LEFT,false)
    case 142: smoke_hover_graph_header(a,e.graph_by_id(&a.project,s.graph).name)
    case 144: smoke_button(.LEFT,true)
    case 145: smoke_button(.LEFT,false)
    case 149: smoke_mouse({730,550})
    case 150: smoke_key(.F3,true)
    case 151: smoke_key(.F3,false)
    case 152,153: smoke_mouse({690,180})
    case 154: smoke_button(.LEFT,true)
    case 155: smoke_button(.LEFT,false); smoke_text(a,"new_proc")
    case 156,157: smoke_hover_popup_choice(a,"Procedure: new_proc")
    case 158: smoke_button(.LEFT,true)
    case 159: smoke_button(.LEFT,false)
    case 163: smoke_mouse(smoke_socket(a,g,s.call,true,1)); smoke_button(.LEFT,true)
    case 164: smoke_mouse(smoke_socket(a,g,s.new_call,false,1))
    case 165: smoke_button(.LEFT,false)
    case 166: smoke_mouse(smoke_socket(a,g,s.old_print,true,0)); smoke_button(.LEFT,true)
    case 167: smoke_mouse(smoke_socket(a,g,s.new_call,false,0))
    case 168: smoke_button(.LEFT,false)
    case 169: smoke_mouse({950,400})
    case 170: smoke_key(.F3,true)
    case 171: smoke_key(.F3,false)
    case 172,173: smoke_mouse({690,180})
    case 174: smoke_button(.LEFT,true)
    case 175: smoke_button(.LEFT,false); smoke_text(a,"print_value")
    case 176,177: smoke_hover_popup_choice(a,"main.print_value")
    case 178: smoke_button(.LEFT,true)
    case 179: smoke_button(.LEFT,false)
    case 182: smoke_mouse(smoke_socket(a,g,s.new_call,true,0)); smoke_button(.LEFT,true)
    case 183: smoke_mouse(smoke_socket(a,g,s.new_print,false,0))
    case 184: smoke_button(.LEFT,false)
    case 185: smoke_mouse(smoke_socket(a,g,s.new_call,true,1)); smoke_button(.LEFT,true)
    case 186: smoke_mouse(smoke_socket(a,g,s.new_print,false,1))
    case 187: smoke_button(.LEFT,false)
    case 188: smoke_key(.HOME,true)
    case 189: smoke_key(.HOME,false)
    case 190,191: smoke_hover_menu_command(a,.Build,"Run")
    case 193: smoke_button(.LEFT,true)
    case 194: smoke_button(.LEFT,false)
    case 198: smoke_key(.LCTRL,true); smoke_key(.O,true)
    case 199: smoke_key(.LCTRL,false); smoke_key(.O,false)
    case 200,201: smoke_hover_menu_command(a,.File,"Open project…")
    case 202: smoke_button(.LEFT,true)
    case 203: smoke_button(.LEFT,false)
    }
    smoke_popup_input(a,frame)
}

SMOKE_POPUP_START :: 204
SMOKE_POPUPS :: [11]Popup{.Settings,.Add,.Helpers,.NewGraph,.Types,.Choose,.ProjectFolder,.Variables,.OperatorType,.OperatorOperation,.Settings}
smoke_popup_input :: proc(a:^Editor,frame:int) {
    offset:=frame-SMOKE_POPUP_START; if offset<0 || offset>=len(SMOKE_POPUPS)*12 { return }
    index,step:=offset/12,offset%12; popups:=SMOKE_POPUPS; popup:=popups[index]
    switch step {
    case 0:
        if index==len(SMOKE_POPUPS)-1 { gfx.set_window_size(500,420) }
        if popup==.Settings { fill_settings(a) }
        if popup==.ProjectFolder { browse_project_folder(a,a.root) }
        if popup==.OperatorType || popup==.OperatorOperation {
            g:=current_graph(a); a.operator_node=0
            if g!=nil {
                for &n in g.nodes { if e.is_operator_node(&n) { a.operator_node=n.id; break } }
                if a.operator_node==0 { a.operator_node=e.create_node(&a.project,g,.Operator,current_scope(a,g),{-200,-200}); a.smoke_state.popup_operator=a.operator_node }
            }
            smoke_expect(a.operator_node!=0,"Operator popup has a valid operator target")
        }
        a.popup=popup; ui.get_container(&a.ui,popup_title(popup)).scroll={}
    case 3,4,5,6:
        // Simulate content overflowing both axes; the close target must not move.
        cnt:=ui.get_container(&a.ui,popup_title(popup))
        cnt.content_size={cnt.rect.w+600,cnt.rect.h+600}; cnt.scroll={160,180}
        a.pending_node=1; a.pending_socket=2; a.pending_output=true; a.replace_id=3
        smoke_mouse({f32(cnt.rect.x+cnt.rect.w)-f32(a.ui.style.title_height)/2,f32(cnt.rect.y)+f32(a.ui.style.title_height)/2})
        if step==5 { smoke_button(.LEFT,true) }
        if step==6 { smoke_button(.LEFT,false) }
    case 8: a.popup=popup
    case 10: smoke_key(.ESCAPE,true)
    case 11: smoke_key(.ESCAPE,false)
    }
}
smoke_verify_popups :: proc(a:^Editor,frame:int) {
    offset:=frame-SMOKE_POPUP_START; if offset<0 || offset>=len(SMOKE_POPUPS)*12 { return }
    index,step:=offset/12,offset%12; popups:=SMOKE_POPUPS; popup:=popups[index]
    cnt:=ui.get_container(&a.ui,popup_title(popup))
    switch step {
    case 2:
        smoke_expect(a.popup==popup,"Popup opens")
        smoke_expect(cnt.rect.x>=0 && cnt.rect.y>=0 && cnt.rect.x+cnt.rect.w<=gfx.window_width() && cnt.rect.y+cnt.rect.h<=gfx.window_height(),"Popup fits resized window")
        if popup==.Settings { smoke_expect(cnt.scroll.x==0 && cnt.content_size.x+a.ui.style.padding*2<=cnt.body.w,"Settings fits without horizontal scrolling") }
        if index==len(SMOKE_POPUPS)-1 { smoke_expect(capture_editor(a,"build/popup-settings-small.png"),"Settings screenshot saved") }
    case 4:
        smoke_expect(cnt.scroll.x>0 && cnt.scroll.y>0,"Popup body scrolls independently of title bar")
    case 7:
        smoke_expect(a.popup==.None,fmt.tprintf("Top-right X closes scrolled %v popup",popup))
        smoke_expect(a.pending_node==0 && a.pending_socket==0 && !a.pending_output && a.replace_id==0,"Closing popup cancels pending insertion and replacement")
    case 9: smoke_expect(a.popup==popup && bool(cnt.open),"Popup reopens after X")
    case 11:
        smoke_expect(a.popup==.None,"Escape closes reopened popup")
        if index==len(SMOKE_POPUPS)-1 {
            if a.smoke_state.popup_operator!=0 { g:=current_graph(a); if g!=nil { e.delete_node(g,a.smoke_state.popup_operator) }; a.smoke_state.popup_operator=0; a.operator_node=0 }
            gfx.set_window_size(1440,920); a.smoke_state.popups_done=true
            fmt.println("Popup smoke passed: all dialog X buttons, horizontal/vertical scroll, reopen, Escape, and narrow window.")
        }
    }
}

// Verify the real input routes without blocking an unattended smoke run on a
// system modal. Native selection and cancel are exercised in desktop UI QA.
smoke_verify_project_open_input :: proc(a:^Editor,frame:int) {
    if frame==198 || frame==203 {
        smoke_expect(a.open_project_at==a.root,"Ctrl+O and File > Open project request the folder picker at the current project")
        a.open_project_at=""
    }
}
smoke_verify :: proc(a:^Editor,frame:int) -> bool {
    smoke_verify_popups(a,frame)
    s:=&a.smoke_state; g:=current_graph(a)
    switch frame {
    case 6: smoke_expect(a.selected==s.literal,"Mouse selection")
    case 14: smoke_expect(e.node_by_id(g,s.literal).position==s.position,"Escape restores G movement")
    case 19: smoke_expect(len(g.nodes)==s.count+1,"Shift+D duplication")
    case 24: smoke_expect(len(g.nodes)==s.count,"Ctrl+Z undo")
    case 29: smoke_expect(len(g.nodes)==s.count+1,"Ctrl+Y redo")
    case 34: smoke_expect(len(g.nodes)==s.count,"Delete removes duplicate")
    case 36:
        smoke_expect(g.id==s.graph && len(a.navigation)==0 && e.node_by_id(g,s.call).position!=s.position,"Dragging a procedure moves the call without entering it")
        s.position=e.node_by_id(g,s.call).position; s.pan=g.pan; s.zoom=g.zoom
    case 38: smoke_expect(g.id==s.graph && a.selected==s.call && len(a.navigation)==0,"One click selects an authored call")
    case 41: smoke_expect(g.id!=s.graph && len(a.navigation)==1,"Double-clicking enters the called procedure")
    case 46: smoke_expect(g.id==s.graph && len(a.navigation)==0 && a.selected==s.call && e.node_by_id(g,s.call).position==s.position && g.pan==s.pan && g.zoom==s.zoom,"Tab restores the caller, selected call, arrangement, and camera")
    case 51: smoke_expect(a.popup==.Add,"F3 opens node search")
    case 56: smoke_expect(a.popup==.None,"Escape closes search")
    case 62: smoke_expect(g.pan!=s.pan,"MMB pans the viewport")
    case 66: smoke_expect(g.zoom!=s.zoom,"Wheel zooms the viewport")
    case 77: smoke_expect(a.popup==.Add,"Shift+A opens node menu")
    case 82: smoke_expect(a.popup==.None && len(g.nodes)==s.count+1 && e.node_by_id(g,a.selected)!=nil && e.node_by_id(g,a.selected).kind==.Literal,"Add dialog inserts a literal")
    case 87: smoke_expect(len(g.nodes)==s.count,"Delete removes new literal")
    case 97: if a.process_job==nil { fmt.eprintln(a.status) }; smoke_expect(a.process_job!=nil,"Build > Run starts compiler")
    case 109: smoke_expect(a.popup==.NewGraph,"File > New procedure opens the signature form")
    case 123: smoke_expect(len(a.project.graphs)==3 && g.name=="new_proc" && len(g.params)==1 && len(g.results)==1,"Procedure signature created visually"); s.authored=g.id
    case 132: smoke_expect(e.node_by_id(g,a.selected)!=nil && e.node_by_id(g,a.selected).kind==.Return,"Return added visually"); s.ret=a.selected
    case 140: smoke_expect(len(g.links)==2,"Return connected to input and execution")
    case 147: smoke_expect(g.id==s.graph,"Graph tab returns to main")
    case 160: smoke_expect(a.selected!=0 && e.node_by_id(g,a.selected).callee_id==s.authored,"New procedure appears in search"); s.new_call=a.selected
    case 180: smoke_expect(a.selected!=0 && e.node_by_id(g,a.selected).callee=="print_value","Catalog wrapper added visually"); s.new_print=a.selected
    case 195: smoke_expect(a.popup==.None && a.process_job!=nil,"Final Run command")
    }
    // The last popup check restores the normal window size after presentation.
    // Capture the next full-size frame.
    if frame>=SMOKE_POPUP_START+len(SMOKE_POPUPS)*12 && a.smoke_state.popups_done && a.process_job!=nil && a.process_reported && e.job_done(a.process_job) {
        sync.mutex_lock(&a.process_job.mutex); output:=strings.clone(strings.to_string(a.process_job.output)); sync.mutex_unlock(&a.process_job.mutex)
        if a.process_job.exit_code!=0 { fmt.eprintln(output) }; smoke_expect(a.process_job.exit_code==0 && strings.count(output,"42")>=2,"Visually authored procedure builds and returns 42")
        smoke_expect(a.catalog!=nil && a.catalog.file_count>=2,"Background catalog loaded")
        smoke_project_open(a)
        fmt.println("Interaction smoke passed: navigation/editing, visual procedure creation, signature, Return connections, reusable call, catalog call, build/run => 42, 42.")
        return true
    }; return false
}

smoke_project_open :: proc(a:^Editor) {
    original:=a.root
    // Populate both mode caches before changing projects. Neither an old
    // relationship map nor its procedure history may survive that boundary.
    switch_view_mode(a,.Relationships)
    smoke_expect(a.view_mode==.Relationships && relation_view(a),"Authored project can inspect Relationships separately")
    switch_view_mode(a,.VisualCode)
    smoke_expect(a.view_mode==.VisualCode && !a.viewing && len(a.project.graphs)==3,"Switching modes restores authored Visual Code")
    smoke_expect(a.mode_views[int(View_Mode.VisualCode)].valid && a.mode_views[int(View_Mode.Relationships)].valid,"Both view modes have saved state before project switching")
    source_root:=e.join_path(original,"Existing project café")
    invalid_root:=e.join_path(original,"Invalid project")
    _=os.make_directory_all(source_root)
    _=os.write_entire_file(e.join_path(source_root,"main.odin"),"package sample\nexisting_proc :: proc() {}\n")
    _=os.make_directory_all(e.join_path(invalid_root,".odviser"))
    _=os.write_entire_file(e.project_path(invalid_root),"invalid json")
    smoke_expect(!open_project_directory(a,e.join_path(original,"Missing folder")) && a.root==original,"Missing folder preserves project")
    smoke_expect(!open_project_directory(a,invalid_root) && a.root==original,"Unreadable project preserves current project")
    checkpoint(a); append(&a.project.config.defines,"PICKER_SMOKE=1")
    smoke_expect(open_project_directory(a,original) && a.dirty,"Choosing current folder preserves unsaved edits")
    a.source_text="old source"; a.source_location.file="old.odin"
    text_set(&a.filter_package,"old package")
    smoke_expect(open_project_directory(a,source_root),"Open existing source folder with spaces and Unicode")
    saved,err:=e.load_project(original)
    smoke_expect(err=="" && len(saved.config.defines)>0 && saved.config.defines[len(saved.config.defines)-1]=="PICKER_SMOKE=1","Save unsaved changes before switching")
    smoke_expect(a.root==source_root && !a.dirty && len(a.project.graphs)==0 && a.active_graph==0,"Existing source folder initializes exploration")
    smoke_expect(a.view_mode==.VisualCode && !a.mode_views[0].valid && !a.mode_views[1].valid && len(a.navigation)==0 && a.visual_code_root_key=="" && a.body_entry_key=="","Project switch resets separate view caches and defaults to Visual Code")
    smoke_expect(a.process_job==nil && a.catalog==nil && len(a.files)==0 && len(a.diagnostics)==0 && a.source_text=="" && a.source_location.file=="" && a.filter_package.length==0,"Project switch clears old jobs and previews")
    smoke_expect(a.index_job!=nil && a.index_job.root==source_root,"Project switch indexes selected folder")
    // Switch back while that index may still be running, exercising job retirement.
    smoke_expect(open_project_directory(a,original) && len(a.project.graphs)==3,"Reopen saved project while indexing")
    browse_project_folder(a,original)
    found:=false; for name in a.folder_names { if name=="Existing project café" { found=true } }
    smoke_expect(a.folder_error=="" && found,"Folder browser lists existing project directories")
    fmt.println("Project-open smoke passed: invalid folders, same-folder edits, Unicode paths, save before switching, cleared previews, job retirement, saved-project reopen, folder browsing.")
}
