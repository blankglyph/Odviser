package main

import "core:fmt"
import "core:strings"
import e "../engine"
import gfx "../desktop"
import ui "../ui"

// Run after the original exploration sequence (including its catalog refresh).
// Source trees are parsed only; captures use the validated local workspace.
catalog_explorer_smoke_done:bool
catalog_explorer_smoke_start:int=-1
catalog_explorer_smoke_root,catalog_explorer_smoke_file:string
catalog_explorer_smoke_entry,catalog_explorer_smoke_name,catalog_explorer_smoke_workspace_key:string
catalog_explorer_smoke_entry_index:int
catalog_explorer_smoke_initial_rows:int
catalog_explorer_smoke_scroll:i32
catalog_explorer_smoke_bottom:f32

catalog_explorer_smoke_rows :: proc(a:^Editor) -> [dynamic]Catalog_Tree_Row {
    matches:=catalog_matches(a)
    filtering:=catalog_tree_filtering(a)
    expanded:=a.catalog_expanded.states; if filtering { expanded=a.catalog_filter_expanded.states }
    workspace:=catalog_workspace_selection(a)
    reveal:=a.catalog_revealed_workspace if a.catalog_revealed_workspace==workspace else View_Selection{}
    return build_catalog_tree(a,matches[:],expanded,filtering,reveal)
}

catalog_explorer_smoke_row :: proc(a:^Editor,key:string) -> (row:Catalog_Tree_Row,index:int,ok:bool) {
    rows:=catalog_explorer_smoke_rows(a)
    for candidate,i in rows { if candidate.key==key { return candidate,i,true } }
    return
}

catalog_explorer_smoke_leaf :: proc(a:^Editor) -> (row:Catalog_Tree_Row,index:int,ok:bool) {
    rows:=catalog_explorer_smoke_rows(a)
    for candidate,i in rows {
        if candidate.kind==.Declaration && candidate.entry_index==catalog_explorer_smoke_entry_index { return candidate,i,true }
    }
    return
}

catalog_explorer_smoke_position :: proc(a:^Editor,row:Catalog_Tree_Row,index:int,disclosure:bool) -> gfx.Vector2 {
    cnt:=catalog_tree_container(a); padding:=a.ui.style.padding
    x:=cnt.body.x+padding+i32(row.depth)*CATALOG_TREE_INDENT+CATALOG_TREE_DISCLOSURE_WIDTH/2
    if !disclosure { x+=46 }
    return {f32(x),f32(cnt.body.y+padding+i32(index)*CATALOG_TREE_ROW_HEIGHT-cnt.scroll.y+CATALOG_TREE_ROW_HEIGHT/2)}
}

catalog_explorer_smoke_reveal :: proc(a:^Editor,index:int) {
    cnt:=catalog_tree_container(a)
    limit:=max(0,cnt.content_size.y+2*a.ui.style.padding-cnt.body.h)
    cnt.scroll.y=clamp(i32(index)*CATALOG_TREE_ROW_HEIGHT-cnt.body.h/3,0,limit)
}

catalog_explorer_smoke_click :: proc(a:^Editor,key:string,disclosure:bool) {
    row,index,ok:=catalog_explorer_smoke_row(a,key)
    smoke_expect(ok,"Explorer branch is available for its mouse click")
    smoke_mouse(catalog_explorer_smoke_position(a,row,index,disclosure))
    if disclosure { smoke_button(.LEFT,true) } else { smoke_open_explorer_row() }
}
catalog_explorer_smoke_hover :: proc(a:^Editor,key:string,disclosure:bool) {
    row,index,ok:=catalog_explorer_smoke_row(a,key)
    smoke_expect(ok,"Explorer branch is available for hover")
    smoke_mouse(catalog_explorer_smoke_position(a,row,index,disclosure))
}

catalog_explorer_smoke_input :: proc(a:^Editor,frame:int) {
    if catalog_explorer_smoke_done || a.catalog==nil || exploration_smoke_frame<0 || frame-exploration_smoke_frame<35 { return }
    if catalog_explorer_smoke_start<0 { catalog_explorer_smoke_start=frame }
    // Preserve injected cursor positions on desktop runtimes between events.
    smoke_mouse(smoke_pointer)
    step:=frame-catalog_explorer_smoke_start
    switch step {
    case 0:
        switch_view_mode(a,.Relationships)
        text_set(&a.query,""); text_set(&a.filter_package,""); text_set(&a.filter_tag,"")
        a.hidden_catalog_kinds={}; a.favorite_only=false; clear_catalog_tree_expansion(&a.catalog_expanded)
        catalog_tree_container(a).scroll={}
        catalog_explorer_smoke_entry_index=-1
        for &entry,i in a.catalog.entries {
            if entry.kind!=.Procedure || entry.body==nil || !entry.project_source || !catalog_visible(a,&entry) { continue }
            if catalog_explorer_smoke_entry_index<0 {
                catalog_explorer_smoke_entry_index=i
                catalog_explorer_smoke_entry=strings.clone(entry.key)
                catalog_explorer_smoke_name=strings.clone(entry.name)
            }
        }
        smoke_expect(catalog_explorer_smoke_entry_index>=0,"Explorer contains a visible procedure with a body")
        rows:=catalog_explorer_smoke_rows(a); catalog_explorer_smoke_initial_rows=len(rows)
        for row in rows { if row.kind==.Directory { catalog_explorer_smoke_root=strings.clone(row.key); break } }
        smoke_expect(catalog_explorer_smoke_root!="","Explorer contains a project directory")
        catalog_explorer_smoke_hover(a,catalog_explorer_smoke_root,true)
    case 1,4,5: catalog_explorer_smoke_hover(a,catalog_explorer_smoke_root,true)
    case 2: catalog_explorer_smoke_click(a,catalog_explorer_smoke_root,true)
    case 3,7,16,19,24,28,41: smoke_button(.LEFT,false)
    case 6: catalog_explorer_smoke_click(a,catalog_explorer_smoke_root,true)
    case 8:
        catalog_explorer_smoke_hover(a,catalog_explorer_smoke_root,false)
    case 9,10,11,12:
        second:=step==10 || step==12
        smoke_button(.LEFT,true,2 if second else 1)
        smoke_button(.LEFT,false)
    case 13:
        focus_declaration(a,&a.catalog.entries[catalog_explorer_smoke_entry_index])
        // Expand the target's ancestor path without opening unrelated files.
        target:=[]int{catalog_explorer_smoke_entry_index}
        rows:=build_catalog_tree(a,target,a.catalog_expanded.states,true)
        for row in rows {
            if row.kind==.Directory || row.kind==.File {
                set_catalog_tree_expansion(&a.catalog_expanded,row.key,true)
                if row.kind==.File { catalog_explorer_smoke_file=strings.clone(row.key) }
            }
        }
        smoke_expect(catalog_explorer_smoke_file!="","Explorer groups declarations under their source file")
    case 14,17:
        // The panel needs one layout pass after expansion before its scroll
        // limit includes files below the first screen of the tree.
        _,index,ok:=catalog_explorer_smoke_row(a,catalog_explorer_smoke_file)
        smoke_expect(ok,"Expanded source path reveals its file"); catalog_explorer_smoke_reveal(a,index)
        catalog_explorer_smoke_hover(a,catalog_explorer_smoke_file,true)
    case 15,18: catalog_explorer_smoke_click(a,catalog_explorer_smoke_file,true)
    case 20:
        set_catalog_tree_expansion(&a.catalog_expanded,catalog_explorer_smoke_root,false)
        set_catalog_tree_expansion(&a.catalog_expanded,catalog_explorer_smoke_file,false)
        text_set(&a.query,catalog_explorer_smoke_name); a.hidden_catalog_kinds=ALL_CATALOG_KINDS-Catalog_Kinds{.Procedure}
        catalog_tree_container(a).scroll={}
    case 21:
        _,index,ok:=catalog_explorer_smoke_leaf(a)
        smoke_expect(ok,"Search reveals a matching declaration beneath its ancestors")
        catalog_explorer_smoke_reveal(a,index)
        row,leaf_index,leaf_ok:=catalog_explorer_smoke_leaf(a); smoke_expect(leaf_ok,"Filtered declaration can be hovered")
        smoke_mouse(catalog_explorer_smoke_position(a,row,leaf_index,false))
    case 22,26:
        if step==22 { catalog_explorer_smoke_workspace_key=strings.clone(a.view_key) }
        row,index,ok:=catalog_explorer_smoke_leaf(a); smoke_expect(ok,"Filtered procedure is available for hover")
        smoke_mouse(catalog_explorer_smoke_position(a,row,index,false))
    case 23,27:
        row,index,ok:=catalog_explorer_smoke_leaf(a); smoke_expect(ok,"Filtered procedure remains available")
        smoke_mouse(catalog_explorer_smoke_position(a,row,index,false))
        smoke_button(.LEFT,true,2 if step==27 else 1)
    case 31:
        text_set(&a.query,""); a.hidden_catalog_kinds={}
        root,_,ok:=catalog_explorer_smoke_row(a,catalog_explorer_smoke_root)
        smoke_expect(ok && !root.expanded,"Clearing search restores the user's collapsed folder")
        clear_catalog_tree_expansion(&a.catalog_expanded)
        matches:=catalog_matches(a); rows:=build_catalog_tree(a,matches[:],a.catalog_expanded.states,true)
        for row in rows { if row.kind==.Directory || row.kind==.File { set_catalog_tree_expansion(&a.catalog_expanded,row.key,true) } }
        catalog_tree_container(a).scroll={}
    case 33:
        cnt:=catalog_tree_container(a)
        smoke_mouse({f32(cnt.body.x+cnt.body.w/2),f32(cnt.body.y+cnt.body.h/2)})
        gfx.scroll_event(-3)
    case 37:
        catalog_tree_container(a).scroll={}; catalog_explorer_smoke_scroll=0
    case 38:
        cnt:=catalog_tree_container(a)
        smoke_mouse({f32(cnt.body.x+cnt.body.w+a.ui.style.scrollbar_size/2),f32(cnt.body.y+6)})
    case 39: smoke_button(.LEFT,true)
    case 40:
        cnt:=catalog_tree_container(a)
        smoke_mouse({f32(cnt.body.x+cnt.body.w+a.ui.style.scrollbar_size/2),f32(cnt.body.y+cnt.body.h-12)})
    case 44:
        catalog_tree_container(a).scroll={}
        _,index,ok:=catalog_explorer_smoke_row(a,catalog_explorer_smoke_file)
        smoke_expect(ok,"File label remains selectable after scrolling")
        catalog_explorer_smoke_reveal(a,index)
        catalog_explorer_smoke_hover(a,catalog_explorer_smoke_file,false)
    case 45,55,56: catalog_explorer_smoke_hover(a,catalog_explorer_smoke_file,false)
    case 46,57: catalog_explorer_smoke_click(a,catalog_explorer_smoke_file,false)
    case 47,52,58,64: smoke_button(.LEFT,false)
    case 49,50,61,62: catalog_explorer_smoke_hover(a,catalog_explorer_smoke_file,true)
    case 51,63: catalog_explorer_smoke_click(a,catalog_explorer_smoke_file,true)
    case 68:
        seen:=make(map[string]int,context.temp_allocator)
        for &entry,index in a.catalog.entries {
            if entry.kind!=.Import || !entry.project_source { continue }
            if prior,exists:=seen[entry.key]; exists {
                if a.catalog.entries[prior].source.file!=entry.source.file {
                    select_catalog_declaration(a,&entry)
                    selected:=selected_catalog_entry(a)
                    smoke_expect(selected==&entry,"Identical import names retain the clicked file in the inspector")
                    break
                }
            } else { seen[entry.key]=index }
        }
        smoke_expect(a.explore_only && !a.drag_catalog && a.process_job==nil,"Explorer interactions retain read-only mode")
    case 69:
        _=apply_declaration_selection_mode(a,&a.catalog.entries[catalog_explorer_smoke_entry_index],source_only=true)
    case 70:
        body:=ui.get_container(&a.ui,"Source view").body
        smoke_mouse({f32(body.x+69),f32(body.y+12)})
        smoke_button(.RIGHT,true)
    case 71: smoke_button(.RIGHT,false)
    case 72:
        smoke_expect(a.popup==.DocumentationMenu,"Right-clicking a declaration opens its documentation menu")
        // Only exercise typing on an empty symbol. Never replace a user's description.
        if documentation_text(a,selected_documentation_target(a).key)!="" {
            smoke_expect(source_link_smoke_text(a,"Edit documentation"),"Existing documentation can be edited")
            close_popup(a)
            switch_view_mode(a,.Relationships)
            catalog_explorer_smoke_done=true
            return
        }
        smoke_hover_popup_choice(a,"Add documentation"); smoke_button(.LEFT,true)
    case 73: smoke_button(.LEFT,false)
    case 75:
        smoke_expect(a.source_tab==DOCUMENTATION_TAB && a.ui.focus_id==a.documentation_id,"Documentation opens with keyboard focus")
        catalog_explorer_smoke_bottom=a.bottom_height
        a.bottom_height=370
        smoke_text(a,"## Usage")
    case 76: smoke_key(.RETURN,true)
    case 77:
        smoke_key(.RETURN,false)
        smoke_text(a,fmt.tprintf("Call `%s` after initialization.\n- **Inputs** must be valid for the duration of the call.\n- **Result** may be *empty*.",catalog_explorer_smoke_name))
        smoke_text(a,"\n\n```odin\nvalid_count :: proc(n: int) -> bool {\n    return n > 0 // Check before calling\n}\n```")
    case 78: smoke_key(.LCTRL,true); smoke_key(.S,true)
    case 79:
        smoke_key(.S,false); smoke_key(.LCTRL,false)
        smoke_expect(!a.dirty && len(a.project.documentation)>0,"Ctrl+S saves the documentation in read-only exploration")
        smoke_mouse({0,0})
        show_entire_source_file(a)
    case 80:
        smoke_expect(a.source_view_content.whole_file && a.source_outline.selected>0 && a.source_tab==DOCUMENTATION_TAB &&
                     source_link_smoke_text(a,"## Usage") && source_link_smoke_text(a,"- **Result** may be *empty*."),
                     "The complete file shows the same Markdown for its selected symbol")
        smoke_expect(source_link_smoke_text(a,"```odin"),"Edit shows the original opening fence")
        exploration_capture(a,"symbol-documentation-edit.png")
    case 81:
        source_link_smoke_hover(a,"Read",false)
        smoke_button(.LEFT,true)
    case 82: smoke_button(.LEFT,false); smoke_mouse({0,0})
    case 83:
        smoke_expect(!a.documentation_editing && !a.dirty && source_link_smoke_text(a,"Usage") &&
                     source_link_smoke_text(a,"Inputs") && source_link_smoke_text(a,"empty") && !source_link_smoke_text(a,"## Usage"),
                     "Read renders headings and inline emphasis without editing the source Markdown")
        source_view_smoke_highlight(a,"valid_count",.Procedure)
        source_view_smoke_highlight(a,"// Check before calling",.Comment)
        exploration_capture(a,"symbol-documentation.png")
    case 84:
        source_outline_smoke_hover_symbol(a,catalog_explorer_smoke_name)
        smoke_button(.RIGHT,true)
    case 85: smoke_button(.RIGHT,false)
    case 86:
        smoke_expect(a.popup==.DocumentationMenu && source_link_smoke_text(a,"Edit documentation"),"The file outline offers to edit existing documentation")
        smoke_key(.ESCAPE,true)
    case 87:
        smoke_key(.ESCAPE,false)
        a.bottom_height=catalog_explorer_smoke_bottom
        entry:=&a.catalog.entries[catalog_explorer_smoke_entry_index]
        set_documentation(a,entry_documentation_target(a,entry).key,"")
        smoke_expect(save_editor(a,include_workspace=false)=="","Remove the temporary description after the smoke test")
        _=apply_declaration_selection_mode(a,entry,source_only=true)
        switch_view_mode(a,.Relationships)
        catalog_explorer_smoke_done=true
        fmt.println("Explorer smoke passed: directory double-click, directory/file disclosure collapse and reopen, expanded/collapsed file labels select source without toggling, disclosures preserve file selection, search ancestor reveal, declaration selection and double-click, wheel and draggable vertical scrollbar.")
    }
}

catalog_explorer_smoke_verify :: proc(a:^Editor,frame:int) {
    if catalog_explorer_smoke_done || catalog_explorer_smoke_start<0 || a.catalog==nil { return }
    step:=frame-catalog_explorer_smoke_start
    switch step {
    case 4:
        row,_,ok:=catalog_explorer_smoke_row(a,catalog_explorer_smoke_root)
        smoke_expect(ok && !row.expanded && len(catalog_explorer_smoke_rows(a))<catalog_explorer_smoke_initial_rows,"Directory disclosure collapses descendants")
    case 8:
        row,_,ok:=catalog_explorer_smoke_row(a,catalog_explorer_smoke_root)
        smoke_expect(ok && row.expanded,"Directory disclosure reopens descendants")
    case 9,10,11,12:
        row,_,ok:=catalog_explorer_smoke_row(a,catalog_explorer_smoke_root)
        expanded:=step==9 || step==12
        smoke_expect(ok && row.expanded==expanded && a.catalog_browse_key==row.key,"Only the second click on a folder label toggles its children")
        smoke_expect(directory_view_active(a) && same_path(a.source_view_selection.path,a.root),"The folder stays open in the editor while its tree branch toggles")
        if step==12 {
            view_preference_smoke_expect_container(a,.Directory,.Relationships)
            smoke_expect(source_link_smoke_text(a,"Up") && source_link_smoke_text(a,"Memory overview"),"The folder header offers navigation and project actions")
            exploration_capture(a,"directory-view.png")
        }
    case 17:
        row,_,ok:=catalog_explorer_smoke_row(a,catalog_explorer_smoke_file)
        _,_,leaf_visible:=catalog_explorer_smoke_leaf(a)
        smoke_expect(ok && !row.expanded && !leaf_visible,"File disclosure hides its declarations")
    case 19:
        row,_,ok:=catalog_explorer_smoke_row(a,catalog_explorer_smoke_file)
        _,_,leaf_visible:=catalog_explorer_smoke_leaf(a)
        smoke_expect(ok && row.expanded && leaf_visible,"File disclosure restores its declarations")
    case 25:
        row,_,ok:=catalog_explorer_smoke_leaf(a)
        smoke_expect(ok && a.catalog_browse_key==row.key && a.view_key==catalog_explorer_smoke_workspace_key && !a.drag_catalog,"A single click browses the filtered declaration while the current workspace remains open")
        exploration_capture(a,"explorer-filtered.png")
    case 29:
        smoke_expect(a.view_mode==.Relationships && a.viewing && a.view.read_only && a.relation_overview && !strings.has_prefix(a.view_key,"body:"),"Double-clicking an explorer declaration in Relationships stays in the relationship view")
        smoke_expect(!a.catalog_expanded.states[catalog_explorer_smoke_root] && !a.catalog_expanded.states[catalog_explorer_smoke_file],"Search reveal preserves normal folder and file collapse choices")
    case 35:
        cnt:=catalog_tree_container(a)
        smoke_expect(cnt.content_size.y>cnt.body.h && cnt.scroll.y>0,"Long explorer lists have a working wheel scrollbar")
        smoke_expect(cnt.scroll.x==0,"Explorer names fit without horizontal scrolling")
    case 42:
        cnt:=catalog_tree_container(a)
        smoke_expect(cnt.scroll.y>catalog_explorer_smoke_scroll,"Dragging the explorer scrollbar moves down the list")
        exploration_capture(a,"explorer-scroll.png")
    case 48,54,60,66:
        row,_,ok:=catalog_explorer_smoke_row(a,catalog_explorer_smoke_file)
        expanded:=step==48 || step==66
        smoke_expect(ok && row.expanded==expanded,"Only the file disclosure changes declaration expansion")
        smoke_expect(a.entry_key=="" && a.catalog_selected_index<0 && catalog_tree_canonical_path(a.source_location.file)==catalog_tree_canonical_path(row.source_file),"File labels select the complete file and disclosure keeps its selection")
    }
}
