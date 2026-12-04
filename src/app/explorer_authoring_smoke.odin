package main

import "core:fmt"
import "core:os"
import "core:strings"
import e "../engine"
import ui "../ui"
import gfx "../desktop"

Explorer_Smoke_State :: struct { step,phase:int, started,done:bool, root,folder,file:string, graph:e.Id, previous_tab, tab_count:int, menu_position:gfx.Vector2, menu_graph_count:int, window_size:[2]i32 }
explorer_smoke_state:Explorer_Smoke_State

explorer_smoke_hover_label :: proc(a:^Editor,label:string) {
    for command in a.ui.commands { if text,ok:=command.variant.(ui.Command_Text); ok && text.str==label {
        smoke_mouse({f32(text.pos[0])+8,f32(text.pos[1])+8}); return
    } }
    smoke_expect(false,fmt.tprintf("Explorer control is visible: %s",label))
}

explorer_smoke_hover_row :: proc(a:^Editor,path:string,kind:Catalog_Tree_Kind,disclosure:=false) {
    key:=catalog_tree_path_key(kind,path); item,index,ok:=catalog_explorer_smoke_row(a,key)
    smoke_expect(ok,"Explorer target is visible"); catalog_explorer_smoke_reveal(a,index)
    smoke_mouse(catalog_explorer_smoke_position(a,item,index,disclosure))
}

explorer_smoke_input :: proc(a:^Editor,frame:int) {
    s:=&explorer_smoke_state; if s.done { return }
    if a.catalog==nil { return }
    smoke_mouse(smoke_pointer)
    if !s.started {
        explorer_smoke_expect_index_bar(a)
        s.started=true; s.root=strings.clone(a.root); s.folder=e.join_path(s.root,"new_package"); s.file=e.join_path(s.folder,"main.odin")
        rows:=catalog_explorer_smoke_rows(a)
        smoke_expect(len(rows)==1 && rows[0].kind==.Directory && len(a.catalog.entries)==0,"A completely empty directory opens with a selectable root")
    }
    right:=s.step==0 || s.step==8 || s.step==11 || s.step==14 || s.step==80 || s.step==83 || s.step==84 || s.step==85 || s.step==87 || s.step==93 || s.step==96 || s.step==101 || s.step==111 || s.step==113 || s.step==116 || s.step==118
    if s.phase<3 {
        switch s.step {
        case 0: explorer_smoke_hover_row(a,s.root,.Directory)
        case 1: smoke_hover_popup_choice(a,"New directory...")
        case 2,5,10,13,16: smoke_hover_popup_choice(a,"Create")
        case 3: explorer_smoke_hover_row(a,s.folder,.Directory)
        case 4: explorer_smoke_hover_label(a,"New file")
        case 6,7: explorer_smoke_hover_row(a,s.folder,.Directory,s.step==7)
        case 70,71: explorer_smoke_hover_row(a,s.folder,.Directory,s.step==71)
        case 8,11,14: explorer_smoke_hover_row(a,s.file,.File)
        case 9: smoke_hover_popup_choice(a,"Add import...")
        case 12: smoke_hover_popup_choice(a,"Add struct...")
        case 15: smoke_hover_popup_choice(a,"Add procedure...")
        case 17: explorer_smoke_hover_row(a,s.file,.File)
        case 18,113,115:
            for &entry in a.catalog.entries { if entry.name=="calculate" {
                rows:=catalog_explorer_smoke_rows(a); for item,index in rows { if item.kind==.Declaration && item.entry_index==catalog_entry_index(a,&entry) {
                    catalog_explorer_smoke_reveal(a,index); smoke_mouse(catalog_explorer_smoke_position(a,item,index,false)); break
                } }; break
            } }
        case 80,84,85:
            explorer_smoke_hover_row(a,s.folder,.Directory)
            if s.step==80 || s.step==85 { p:=smoke_pointer; p.x+=80; smoke_mouse(p) }
            s.menu_position=smoke_pointer
        case 81,82: explorer_smoke_hover_label(a,"Edit")
        case 83:
            explorer_smoke_hover_row(a,s.root,.Directory); s.menu_position=smoke_pointer
        case 87,93,96,101:
            if s.step==96 { a.explore_only=true; s.menu_graph_count=len(a.project.graphs) }
            explorer_smoke_hover_row(a,s.file,.File); s.menu_position=smoke_pointer
        case 91: smoke_mouse({a.canvas.x+a.canvas.width/2,a.canvas.y+a.canvas.height/2})
        case 92: smoke_hover_popup_choice(a,"Cancel")
        case 94:
            cnt:=ui.get_container(&a.ui,popup_title(.ExplorerMenu))
            smoke_mouse({f32(cnt.rect.x+cnt.rect.w/2),f32(cnt.rect.y+MENU_PADDING+MENU_ROW_HEIGHT+EXPLORER_MENU_SEPARATOR/2)})
        case 97: smoke_hover_popup_choice(a,"Add procedure...")
        case 121,122: smoke_hover_popup_choice(a,EXPLORER_OPEN_TAB_LABEL)
        case 116,118:
            a.explore_only=true
            explorer_smoke_hover_row(a,s.folder,.Directory)
        case 117: smoke_hover_popup_choice(a,"Exclude from analysis")
        case 119: smoke_hover_popup_choice(a,"Include in analysis")
        case 99:
            smoke_mouse({f32(gfx.window_width()-3),f32(gfx.window_height()-3)})
            explorer_open_context_menu(a,s.file,.File,smoke_pointer)
        case 104:
            if s.phase==0 {
                s.window_size={gfx.window_width(),gfx.window_height()}; gfx.set_window_size(620,260)
                smoke_mouse({600,245}); explorer_open_context_menu(a,s.file,.File,smoke_pointer)
            }
        case 107:
            cnt:=ui.get_container(&a.ui,popup_title(.ExplorerMenu))
            smoke_mouse({f32(cnt.rect.x+cnt.rect.w/2),f32(cnt.rect.y+cnt.rect.h/2)})
        case 108,109:
            cnt:=ui.get_container(&a.ui,popup_title(.ExplorerMenu))
            y:=cnt.body.y+cnt.body.h-5; if s.step==109 { y=cnt.body.y+5 }
            smoke_mouse({f32(cnt.rect.x+cnt.rect.w-a.ui.style.scrollbar_size/2),f32(y)})
        case 111:
            cnt:=catalog_tree_container(a); smoke_mouse({f32(cnt.body.x+20),f32(cnt.body.y+cnt.body.h-20)})
        case 19:
            explorer_smoke_finish(a); s.step=20; s.phase=0; return
        case 20:
            toggle_catalog_tree_branch(&a.catalog_expanded,Catalog_Tree_Row{key=catalog_tree_path_key(.Directory,s.folder),kind=.Directory})
            toggle_catalog_tree_branch(&a.catalog_expanded,Catalog_Tree_Row{key=catalog_tree_path_key(.File,s.file),kind=.File})
            a.explorer_selected_path=s.file; a.explorer_selected_kind=.File
            s.done=true; return
        }
    }
    if s.step==81 || s.step==99 || s.step==104 { s.phase+=1; return }
    if s.step==107 {
        if s.phase==3 { gfx.scroll_event(-3) }
        s.phase+=1; return
    }
    if s.step==108 {
        if s.phase==3 { smoke_button(.LEFT,true) }
        s.phase+=1; return
    }
    if s.step==109 {
        if s.phase==4 { smoke_button(.LEFT,false) }
        s.phase+=1; return
    }
    key:gfx.KeyboardKey
    switch s.step {
    case 86,95,98,100,103,110,112,114: key=.ESCAPE
    case 72,88,89,120: key=.DOWN
    case 73,74: key=.LEFT
    case 75: key=.RIGHT
    case 90: key=.RETURN
    case 102: key=.UP
    case 105: key=.END
    case 106: key=.HOME
    }
    if key!=nil {
        if s.phase==3 { smoke_key(key,true) }
        if s.phase==4 { smoke_key(key,false) }
        s.phase+=1; return
    }
    mouse_button:=gfx.MouseButton.LEFT; if right { mouse_button=.RIGHT }
    if s.phase==3 {
        if s.step==17 || s.step==18 { smoke_open_explorer_row() }
        else { smoke_button(mouse_button,true,2 if s.step==115 else 1) }
    }
    if s.phase==4 { smoke_button(mouse_button,false) }
    s.phase+=1
}

// Inspect the rendered Source Explorer row. Even the empty startup project
// and the two fast scope rebuilds must present an actual bar.
explorer_smoke_expect_index_bar :: proc(a:^Editor) {
    heading:ui.Vec2
    for cmd in a.ui.commands {
        if label,ok:=cmd.variant.(ui.Command_Text); ok && label.str=="Source Explorer" { heading=label.pos }
        if rect,ok:=cmd.variant.(ui.Command_Rect); ok && heading.y>0 &&
           rect.color==a.ui.style.colors[.BORDER] && rect.rect.h==4 && rect.rect.w>0 &&
           rect.rect.x==heading.x && rect.rect.y>heading.y && rect.rect.y<heading.y+65 { return }
    }
    smoke_expect(false,"Source Explorer shows the indexing bar below its heading")
}

explorer_smoke_verify :: proc(a:^Editor,frame:int) -> bool {
    s:=&explorer_smoke_state; if s.done { return true }; if !s.started || s.phase<6 { return false }
    switch s.step {
    case 0:
        smoke_expect(a.popup==.ExplorerMenu && a.explorer_context_kind==.Directory,"Right click opens directory actions")
        smoke_expect(capture_editor(a,e.join_path(e.metadata_dir(a.root),"explorer-directory-menu.png")),"Directory menu screenshot stays local")
    case 1:
        smoke_expect(a.popup==.ExplorerCreate && a.explorer_action==.Directory,fmt.tprintf("Directory menu opens its creation dialog (%v / %v)",a.popup,a.explorer_action))
        text_set(&a.explorer_name,"new_package")
    case 2: smoke_expect(a.popup==.None && os.is_directory(s.folder),"Create directory writes under the clicked root")
    case 3:
        smoke_expect(same_path(a.catalog_browse_directory,s.folder),"Directory label selects the creation destination")
        smoke_expect(!a.catalog_expanded.states[catalog_tree_path_key(.Directory,s.folder)],"Clicking an empty directory label does not expand it")
    case 4:
        smoke_expect(a.popup==.ExplorerCreate && same_path(a.explorer_context_path,s.folder),"New file uses the selected directory")
        text_set(&a.explorer_name,"main.odin"); text_set(&a.explorer_package,"main")
    case 5: smoke_expect(os.exists(s.file) && a.popup==.None,"Package-only file is created inside the selected directory")
    case 6:
        item,_,ok:=catalog_explorer_smoke_row(a,catalog_tree_path_key(.Directory,s.folder))
        smoke_expect(ok && item.expanded,"Selecting an expanded folder label retains expansion")
    case 7:
        item,_,ok:=catalog_explorer_smoke_row(a,catalog_tree_path_key(.Directory,s.folder))
        smoke_expect(ok && !item.expanded,"Only the arrow collapses the folder")
    case 70:
        item,_,ok:=catalog_explorer_smoke_row(a,catalog_tree_path_key(.Directory,s.folder))
        smoke_expect(ok && !item.expanded && same_path(a.catalog_browse_directory,s.folder),"Selecting a collapsed folder keeps its descendants hidden")
    case 71:
        item,_,ok:=catalog_explorer_smoke_row(a,catalog_tree_path_key(.Directory,s.folder))
        smoke_expect(ok && item.expanded,"The arrow reopens the folder")
    case 72: smoke_expect(a.catalog_browse_key==catalog_tree_path_key(.File,s.file),"Down browses the first child file")
    case 73: smoke_expect(same_path(a.catalog_browse_directory,s.folder),"Left on a file browses its parent")
    case 74,75:
        item,_,ok:=catalog_explorer_smoke_row(a,catalog_tree_path_key(.Directory,s.folder))
        smoke_expect(ok && item.expanded==(s.step==75),"Left collapses the folder and Right reopens it")
    case 8:
        smoke_expect(a.popup==.ExplorerMenu && a.explorer_context_kind==.File,"Right click opens file declaration actions")
        smoke_expect(capture_editor(a,e.join_path(e.metadata_dir(a.root),"explorer-file-menu.png")),"File menu screenshot stays local")
        for label in ([]string{"Add import...","Add procedure...","Add struct...","Add enum...","Add union...","Add type alias...","Add constant...","Add global variable...","Add foreign import...","Add Odin declaration..."}) { smoke_hover_popup_choice(a,label) }
    case 9: text_set(&a.explorer_value,"core:fmt"); text_set(&a.explorer_name,"fmt")
    case 10:
        data,_:=os.read_entire_file(s.file,context.allocator); smoke_expect(strings.contains(string(data),"import fmt \"core:fmt\""),"File menu adds an import to that file")
    case 11: smoke_expect(a.popup==.ExplorerMenu,"File context menu reopens after indexing")
    case 12: text_set(&a.explorer_name,"Value"); text_set(&a.explorer_params,"count:i32")
    case 13:
        data,_:=os.read_entire_file(s.file,context.allocator); smoke_expect(strings.contains(string(data),"Value :: struct"),fmt.tprintf("File menu adds a type to that file (%v, %s)",a.popup,a.explorer_error))
    case 14: smoke_expect(a.popup==.ExplorerMenu,"File retains its context menu after a type addition")
    case 15: text_set(&a.explorer_name,"calculate"); text_set(&a.explorer_params,"input:i32"); text_set(&a.explorer_results,"result:i32")
    case 16:
        g:=current_graph(a); smoke_expect(a.popup==.None && g!=nil && !g.read_only && g.source_file=="main.odin","New file procedure opens as an editable graph")
        s.graph=g.id
        data,_:=os.read_entire_file(s.file,context.allocator); smoke_expect(strings.contains(string(data),"calculate :: proc(input: i32)") && strings.contains(string(data),"Value :: struct") && strings.count(string(data),"core:fmt")==1,"Procedure creation preserves previous file declarations and imports")
    case 17:
        smoke_expect(a.source_location.file!="" && same_path(a.source_location.file,s.file),"File label selects source")
        a.preferred_view_mode=.VisualCode
    case 18: smoke_expect(!a.viewing && a.active_graph==s.graph && len(a.navigation)==1 && a.navigation[0].kind==.ProcedureRoot,"Explicit Explorer activation opens the editable procedure with its signature card as parent")
    case 115: smoke_expect(current_graph(a)!=nil && current_graph(a).id==s.graph && !current_graph(a).read_only && len(a.navigation)==1,"A second click on the same Explorer procedure keeps its editable body at the same depth")
    case 80,83,84,85:
        path:=s.folder; if s.step==83 { path=s.root }
        cnt:=ui.get_container(&a.ui,popup_title(.ExplorerMenu))
        smoke_expect(a.popup==.ExplorerMenu && same_path(a.explorer_context_path,path) && a.explorer_menu_position==e.Vec2{s.menu_position.x,s.menu_position.y},"Every right-click uses the current target and current pointer, including an already-open menu")
        smoke_expect(cnt.rect.x==i32(s.menu_position.x)+2 && cnt.rect.y==i32(s.menu_position.y)+2 && cnt.rect.h==explorer_menu_content_height(explorer_menu_items(a,false)),"Directory menu fits its commands and starts next to the pointer")
    case 81: smoke_expect(a.popup==.ExplorerMenu,"Moving away without clicking keeps the context menu open")
    case 82: smoke_expect(a.popup==.None,"Clicking away closes the menu and absorbs the click instead of opening the Edit menu underneath")
    case 86,95,98,100,103,110,112,114:
        smoke_expect(a.popup==.None,"Escape dismisses the context menu")
        if s.step==98 { a.explore_only=false }
        if s.step==110 { gfx.set_window_size(s.window_size[0],s.window_size[1]) }
    case 87,93,101: smoke_expect(a.popup==.ExplorerMenu && same_path(a.explorer_context_path,s.file),"A fresh file right-click opens its contextual actions")
    case 88,89,120:
        index:=2 if s.step==120 else s.step-88
        smoke_expect(a.popup==.ExplorerMenu && a.explorer_menu_keyboard && a.explorer_menu_selected==index,"Down selects the first command and advances through commands without selecting separators")
    case 90: smoke_expect(a.popup==.ExplorerCreate && a.explorer_action==.Procedure,"Enter closes the menu and opens the selected command's creation dialog")
    case 91: smoke_expect(a.popup==.ExplorerCreate,"The creation form retains ordinary dialog behavior")
    case 92: smoke_expect(a.popup==.None,"The creation form cancels normally")
    case 94: smoke_expect(a.popup==.ExplorerMenu,"Clicking a separator does not execute a command or dismiss the menu")
    case 96:
        smoke_expect(a.popup==.ExplorerMenu && explorer_menu_error(a)!="","Read-only projects display unavailable write actions")
        menu:=ui.get_container(&a.ui,popup_title(.ExplorerMenu))
        hint:=false
        for draw in a.ui.commands {
            label,ok:=draw.variant.(ui.Command_Text)
            if !ok || !ui.contains(menu.body,label.pos) { continue }
            smoke_expect(label.str!="Source is read-only","The Explorer context menu has no read-only banner")
            if label.str==EXPLORER_OPEN_TAB_SHORTCUT { hint=true }
        }
        smoke_expect(hint,"The open command displays the Ctrl+Click shortcut")
        s.previous_tab=a.tabs.active; s.tab_count=len(a.tabs.items)
    case 97: smoke_expect(a.popup==.ExplorerMenu && len(a.project.graphs)==s.menu_graph_count,"Clicking a disabled read-only action does not open a form or create anything")
    case 121:
        smoke_expect(a.popup==.None && len(a.tabs.items)==s.tab_count+1 && a.tabs.active!=s.previous_tab,"Open in New Tab works on a read-only file")
        smoke_expect(a.view_mode==.Source && a.source_view_content.whole_file && same_path(a.source_view_content.file,s.file),"The new Source tab shows the clicked file")
        close_editor_tab(a,a.tabs.active)
    case 99:
        cnt:=ui.get_container(&a.ui,popup_title(.ExplorerMenu))
        smoke_expect(a.popup==.ExplorerMenu && cnt.rect.x>=0 && cnt.rect.y>=0 && cnt.rect.x+cnt.rect.w<=gfx.window_width() && cnt.rect.y+cnt.rect.h<=gfx.window_height(),fmt.tprintf("Bottom-right menu fits the window (popup %v, rect %v, window %dx%d, focused %v)",a.popup,cnt.rect,gfx.window_width(),gfx.window_height(),gfx.focused()))
        smoke_expect(cnt.rect.x<i32(smoke_pointer.x) && cnt.rect.y<i32(smoke_pointer.y),"Edge menus flip to the left and above the pointer")
        smoke_expect(capture_editor(a,e.join_path(e.metadata_dir(s.root),"context-menu-edge.png")),"Context-menu edge screenshot stays local")
    case 102: smoke_expect(a.popup==.ExplorerMenu && a.explorer_menu_keyboard && a.explorer_menu_selected==len(explorer_menu_items(a,false))-1,"Up from an unselected menu focuses its last command")
    case 104:
        cnt:=ui.get_container(&a.ui,popup_title(.ExplorerMenu))
        smoke_expect(a.popup==.ExplorerMenu && cnt.rect.h<=gfx.window_height() && cnt.content_size.y>cnt.body.h,"Short windows keep the command list inside the viewport with a vertical scrollbar")
    case 105:
        cnt:=ui.get_container(&a.ui,popup_title(.ExplorerMenu))
        smoke_expect(a.popup==.ExplorerMenu && a.explorer_menu_selected==len(explorer_menu_items(a,false))-1 && cnt.scroll.y>0 && cnt.scroll.x==0,"End selects and reveals the last command without horizontal scrolling")
    case 106: smoke_expect(a.explorer_menu_selected==0 && ui.get_container(&a.ui,popup_title(.ExplorerMenu)).scroll.y==0,"Home selects and reveals the first command")
    case 107: smoke_expect(ui.get_container(&a.ui,popup_title(.ExplorerMenu)).scroll.y>0,"Mouse wheel scrolls a tall context menu")
    case 108: smoke_expect(a.popup==.ExplorerMenu && a.ui.focus_id!=0,"The menu scrollbar receives its own mouse press after background input is captured")
    case 109: smoke_expect(a.popup==.ExplorerMenu && ui.get_container(&a.ui,popup_title(.ExplorerMenu)).scroll.y==0,"Dragging the scrollbar thumb moves the menu back to the first command")
    case 111: smoke_expect(a.popup==.ExplorerMenu && a.explorer_context_kind==.Directory && same_path(a.explorer_context_path,s.root),"Right-clicking empty Explorer space offers creation under the root when a file was selected")
    case 113:
        smoke_expect(a.popup==.ExplorerMenu && a.explorer_context_kind==.File && same_path(a.explorer_context_path,s.file),"Right-clicking a declaration offers actions for its original file")
        s.previous_tab=a.tabs.active; s.tab_count=len(a.tabs.items)
    case 122:
        smoke_expect(a.popup==.None && len(a.tabs.items)==s.tab_count+1 && a.tabs.active!=s.previous_tab,"Opening a declaration creates a separate tab")
        title,_:=editor_tab_caption(a)
        smoke_expect(title=="calculate","The new tab opens the clicked declaration itself")
        close_editor_tab(a,a.tabs.active)
    case 116,118: smoke_expect(a.popup==.ExplorerMenu && same_path(a.explorer_context_path,s.folder),"Read-only Explorer opens the folder scope menu")
    case 117,119:
        if a.catalog==nil { return false }
        explorer_smoke_expect_index_bar(a)
        item,_,found:=catalog_explorer_smoke_row(a,catalog_tree_path_key(.Directory,s.folder))
        smoke_expect(found && (item.exclusion==.Path)==(s.step==117),"The folder's excluded state follows the menu choice")
        if s.step==117 {
            grey:=false
            for draw in a.ui.commands {
                if text,ok:=draw.variant.(ui.Command_Text); ok && strings.has_prefix(text.str,item.label) && text.color==a.ui.style.colors[.DISABLED_TEXT] {
                    grey=true; break
                }
            }
            smoke_expect(grey,"The excluded folder is drawn in the disabled text colour")
        }
        indexed:=false
        for &entry in a.catalog.entries { if entry.name=="calculate" { indexed=true; break } }
        smoke_expect(indexed==(s.step==119),"Folder scope removes and restores its declarations")
        if s.step==119 { a.explore_only=false }
    }
    s.phase=0
    switch s.step {
    case 7: s.step=70
    case 75: s.step=8
    case 18: s.step=115
    case 115: s.step=80
    case 89: s.step=120
    case 120: s.step=90
    case 97: s.step=121
    case 121: s.step=98
    case 113: s.step=122
    case 122: s.step=114
    case 114: s.step=116
    case 119: s.step=19
    case: s.step+=1
    }
    return false
}

explorer_smoke_finish :: proc(a:^Editor) {
    s:=&explorer_smoke_state
    // Exercise the remaining forms through the same dialog submission path.
    kinds:=[6]e.Source_Item{.Enum,.Union,.Alias,.Constant,.Global,.Declaration}
    names:=[6]string{"Mode","Choice","Count","LIMIT","counter",""}
    values:=[6]string{"Idle, Active","","","7","0","Extra :: 9"}
    types:=[6]string{"","i32, string","i32","","i32",""}
    for kind,index in kinds {
        a.explorer_context_path=s.file; a.explorer_context_kind=.File; explorer_begin_create(a,kind)
        text_set(&a.explorer_name,names[index]); text_set(&a.explorer_value,values[index]); text_set(&a.explorer_type,types[index])
        smoke_expect(explorer_create_submit(a),fmt.tprintf("File dialog creates %v: %s",kind,a.explorer_error))
    }
    a.explorer_context_path=s.file; explorer_begin_create(a,.Constant); text_set(&a.explorer_name,"LIMIT"); text_set(&a.explorer_value,"1")
    before,_:=os.read_entire_file(s.file,context.allocator)
    smoke_expect(!explorer_create_submit(a) && a.explorer_error!="","Duplicate declaration stays in the dialog with an error")
    after,_:=os.read_entire_file(s.file,context.allocator); smoke_expect(string(after)==string(before),"Rejected additions preserve source")
    close_popup(a)
    files,diagnostics:=e.generate(&a.project,a.root); smoke_expect(len(diagnostics)==0 && e.write_generated(a.root,&a.project,files[:])=="","All file additions survive procedure regeneration")
    root:=strings.clone(a.root); other:=e.join_path(root,"other-project"); _=os.make_directory_all(other)
    smoke_expect(open_project_directory(a,other) && open_project_directory(a,root),"File procedures save and reopen")
    g:=e.graph_by_id(&a.project,s.graph); smoke_expect(g!=nil && g.source_file=="main.odin","Reopened graph remembers its selected source file")
    a.explore_only=true; a.explorer_context_path=s.file; explorer_begin_create(a,.Constant)
    smoke_expect(!explorer_create_submit(a) && a.explorer_error!="","Read-only source menus cannot create declarations")
    a.explore_only=false; close_popup(a); open_graph(a,s.graph); frame_graph(a,false)
    fmt.println("Explorer authoring smoke passed: pointer-anchored compact menus, repeated right-click targets, absorbed click-away dismissal, Escape, arrow/Enter navigation, inert separators and disabled read-only actions, edge placement, short-window wheel/keyboard/thumb scrolling, empty-space and declaration targets; folder/file creation, editable procedures, source preservation, duplicates and save/reopen.")
}
