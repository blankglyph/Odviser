package main

import "core:strings"
import "core:fmt"
import e "../engine"
import gfx "../desktop"
import ui "../ui"

editor_tab_smoke_input :: proc(a:^Editor,phase:int) {
    s:=&source_view_smoke_state
    switch phase {
    case 0:
        for &entry in a.catalog.entries { if entry.name=="look_here" { select_catalog_declaration(a,&entry); break } }
    case 1: ui.get_container(&a.ui,"Source view").scroll=s.call_site_scroll
    case 2,3: source_link_smoke_hover(a,"lookup",true)
    case 4: smoke_key(.LCTRL,true); smoke_button(.LEFT,true)
    // The key was held at mouse-down, even if released before mouse-up.
    case 5: smoke_key(.LCTRL,false); smoke_button(.LEFT,false)
    case 6:
        source_link_smoke_hover(a,"Definition links",false); smoke_button(.LEFT,true); smoke_button(.LEFT,false)
    case 7: smoke_key(.LCTRL,true); smoke_key(.LSHIFT,true); smoke_key(.TAB,true)
    case 8: smoke_key(.TAB,false); smoke_key(.LSHIFT,false); smoke_key(.LCTRL,false)
    case 10:
        bar:=ui.get_container(&a.ui,"Editor tabs")
        found:=false
        glyph:=ui.Rect{}
        for cmd in a.ui.commands {
            if icon,ok:=cmd.variant.(ui.Command_Icon); ok && icon.id==.FILE && ui.contains(bar.rect,{icon.rect.x,icon.rect.y}) { glyph=icon.rect }
            if label,ok:=cmd.variant.(ui.Command_Text); ok && label.str=="provider.odin" && ui.contains(bar.rect,label.pos) {
                found=glyph.w>0 && label.pos.x>=glyph.x+glyph.w && label.pos.x-glyph.x<32
                smoke_mouse({f32(glyph.x+glyph.w/2),f32(glyph.y+glyph.h/2)}); break
            }
        }
        smoke_expect(found,"The definition tab keeps its clickable file icon while inactive")
    case 11: smoke_button(.LEFT,true)
    case 12:
        smoke_button(.LEFT,false)
        root_key:=catalog_tree_path_key(.Directory,a.root)
        defs_key:=catalog_tree_path_key(.Directory,e.join_path(a.root,"defs"))
        for key in ([2]string{root_key,defs_key}) {
            if expanded,exists:=a.catalog_expanded.states[key]; !exists || expanded {
                toggle_catalog_tree_branch(&a.catalog_expanded,{key=key,kind=.Directory,expanded=true})
            }
        }
        // Start with the tree below the target, as after scrolling a long file.
        tree:=catalog_tree_container(a)
        tree.scroll.y=tree.content_size.y
    case 13: smoke_key(.LCTRL,true); smoke_key(.W,true)
    case 14: smoke_key(.W,false); smoke_key(.LCTRL,false)
    case 15: text_set(&a.query,"Record"); a.hidden_catalog_kinds={}
    case 17,18: view_preference_smoke_hover_entry(a,s.record)
    case 19: smoke_key(.LCTRL,true); smoke_button(.LEFT,true)
    case 20: smoke_button(.LEFT,false); smoke_key(.LCTRL,false)
    case 21: text_set(&a.query,"")
    case 22: smoke_key(.LCTRL,true); smoke_key(.T,true)
    case 23: smoke_key(.T,false); smoke_key(.LCTRL,false)
    case 24:
        bar:=ui.get_container(&a.ui,"Editor tabs")
        last:=ui.Rect{}
        for cmd in a.ui.commands {
            icon,ok:=cmd.variant.(ui.Command_Icon)
            if ok && icon.id==.CLOSE && ui.contains(bar.rect,{icon.rect.x,icon.rect.y}) { last=icon.rect }
        }
        smoke_expect(last.w>0,"The new tab has a close control")
        smoke_mouse({f32(last.x+last.w/2),f32(last.y+last.h/2)})
    case 25: smoke_button(.LEFT,true)
    case 26: smoke_button(.LEFT,false)
    case 27:
        view_preference_smoke_hover_entry(a,s.main)
        smoke_button(.LEFT,true); smoke_button(.LEFT,false)
    case 28: smoke_key(.LCTRL,true); smoke_key(.TAB,true)
    case 29: smoke_key(.TAB,false); smoke_key(.LCTRL,false)
    case 30:
        text_set(&a.query,"look_here")
        smoke_key(.LCTRL,true); smoke_key(.TAB,true)
    case 31:
        smoke_key(.TAB,false); smoke_key(.LCTRL,false)
        root_key:=catalog_tree_path_key(.Directory,a.root)
        for key in ([2]string{root_key,s.file_key}) {
            if expanded,exists:=a.catalog_filter_expanded.states[key]; !exists || expanded {
                toggle_catalog_tree_branch(&a.catalog_filter_expanded,{key=key,kind=.Directory,expanded=true})
            }
        }
    case 32:
        text_set(&a.query,"")
        a.catalog_revealed_workspace={}
    case 33:
        root_key:=catalog_tree_path_key(.Directory,a.root)
        for key in ([2]string{root_key,s.file_key}) {
            if expanded,exists:=a.catalog_expanded.states[key]; !exists || expanded {
                toggle_catalog_tree_branch(&a.catalog_expanded,{key=key,kind=.Directory,expanded=true})
            }
        }
    case 34: view_preference_smoke_hover_row(a,catalog_tree_path_key(.Directory,a.root),true)
    case 36: view_preference_smoke_hover_row(a,s.file_key,true)
    case 35,37: smoke_button(.LEFT,true); smoke_button(.LEFT,false)
    case 39:
        for &entry in a.catalog.entries {
            if entry.name=="scroll_symbol_99" { select_catalog_declaration(a,&entry); break }
        }
        text_set(&a.query,"scroll_symbol")
        a.hidden_catalog_kinds={.Procedure}
    case 40:
        for key in ([2]string{catalog_tree_path_key(.Directory,a.root),s.file_key}) {
            if expanded,exists:=a.catalog_filter_expanded.states[key]; !exists || expanded {
                toggle_catalog_tree_branch(&a.catalog_filter_expanded,{key=key,kind=.Directory,expanded=true})
            }
        }
    case 41:
        bar:=editor_tab_smoke_workspace_bar(a,catalog_tree_path_key(.Directory,a.root))
        smoke_mouse({f32(bar.x+1),f32(bar.y+bar.h/2)})
    case 42:
        smoke_mouse(smoke_pointer)
        smoke_button(.LEFT,true); smoke_button(.LEFT,false)
    case 44:
        catalog_tree_container(a).scroll.y=0
        editor_tab_smoke_hover_tab(a,"scroll_symbol_99")
        smoke_button(.RIGHT,true)
    case 45,48,51: smoke_button(.RIGHT,false)
    case 46:
        smoke_hover_popup_choice(a,EDITOR_TAB_REVEAL_LABEL)
        smoke_button(.LEFT,true); smoke_button(.LEFT,false)
    case 47,50:
        editor_tab_smoke_hover_tab(a,"look_here")
        smoke_button(.RIGHT,true)
    case 49: smoke_button(.LEFT,true); smoke_button(.LEFT,false)
    case 52: smoke_key(.RETURN,true)
    case 53: smoke_key(.RETURN,false)
    case 54:
        switch_editor_tab(a,1)
        text_set(&a.query,"")
        a.hidden_catalog_kinds={}
    }
}

editor_tab_smoke_verify :: proc(a:^Editor,phase:int) {
    s:=&source_view_smoke_state
    switch phase {
    case 6,12:
        smoke_expect(len(a.tabs.items)==2 && a.tabs.active==1 && a.source_view_content.whole_file && strings.has_suffix(a.source_view_content.file,"provider.odin") && a.source_view_target_line==4,"Ctrl+click opens the definition at its line in an independent tab")
        title,symbol:=editor_tab_caption(a)
        file,is_file:=symbol.(Catalog_Tree_Kind)
        smoke_expect(title=="provider.odin" && is_file && file==.File,"Ctrl+click uses the destination file's tab caption and icon")
        smoke_expect(len(a.source_history.entries)==1,"The definition has its own source history")
        smoke_expect(!a.definition_links_enabled,"The definition tab retains its unchecked setting")
        if phase==12 {
            editor_tab_smoke_expect_revealed(a)
            key:=catalog_tree_path_key(.Directory,e.join_path(a.root,"defs"))
            smoke_expect(a.catalog_expanded.states[key],"Switching to a source file expands its collapsed directory")
        }
    case 8,14:
        smoke_expect(a.definition_links_enabled,"The caller tab keeps its own checked setting")
        smoke_expect(a.tabs.active==0 && a.source_view_content.title=="look_here" && ui.get_container(&a.ui,"Source view").scroll==s.call_site_scroll,"Switching or closing returns to the caller at its exact horizontal and vertical offsets")
    case 20,26:
        smoke_expect(len(a.tabs.items)==2 && a.tabs.active==1 && a.source_view_content.title=="Record","The Explorer type has its own tab and closing the blank tab returns to it")
        if phase==20 {
            bar:=ui.get_container(&a.ui,"Editor tabs")
            icons:bit_set[ui.Icon]
            for cmd in a.ui.commands {
                if icon,ok:=cmd.variant.(ui.Command_Icon); ok && ui.contains(bar.rect,{icon.rect.x,icon.rect.y}) { icons+={icon.id} }
            }
            smoke_expect(.TYPE in icons && .PROCEDURE in icons,"The active type tab and inactive procedure tab reuse their Explorer symbols")
            sidebar_smoke_capture(a,"editor-tabs.png")
        }
    case 23: smoke_expect(len(a.tabs.items)==3 && !a.source_view_content.available,"New tab opens an empty editor")
    case 27,29:
        workspace:=catalog_workspace_selection(a)
        expected:="Record" if phase==27 else "look_here"
        smoke_expect(a.source_view_content.title==expected && workspace.entry_key==a.entry_key,"The active row follows the tab while a different Explorer row is browsed")
        browse,_,ok:=catalog_explorer_smoke_row(a,a.catalog_browse_key)
        smoke_expect(ok && browse.label=="main" && !catalog_workspace_row(a,browse,workspace),"The independent browsing selection survives the tab switch")
        if phase==29 {
            active_mark,browse_fill:bool
            for draw in a.ui.commands {
                if rect,ok:=draw.variant.(ui.Command_Rect); ok && draw.clip==a.catalog_tree_area {
                    active_mark=active_mark || rect.color==a.ui.style.colors[.SELECTION_BG] && rect.rect.h==CATALOG_TREE_ROW_HEIGHT && rect.rect.w>100
                    browse_fill=browse_fill || rect.color==CATALOG_BROWSE_BACKGROUND && rect.rect.h==CATALOG_TREE_ROW_HEIGHT && rect.rect.w>100
                    smoke_expect(rect.color!=CATALOG_BROWSE_MARK,"The standalone purple highlight has no colored border")
                }
            }
            smoke_expect(active_mark && browse_fill,"Both selections render as distinct full-row highlights")
        }
    case 31:
        smoke_expect(a.source_view_content.title=="Record" && text_get(&a.query)=="look_here","Switching to a filtered-out declaration preserves the search")
        editor_tab_smoke_expect_revealed(a)
        smoke_expect(a.catalog_filter_expanded.states[s.file_key],"The active declaration's collapsed file expands in the filtered tree")
        for row in a.catalog_tree_cache.rows {
            if row.kind==.Declaration {
                smoke_expect(row.label=="Record" || row.label=="look_here","Revealing the active declaration leaves unrelated rows filtered")
            }
        }
    case 33,36,38:
        expected:=""
        if phase==33 { expected=catalog_tree_path_key(.Directory,a.root) }
        if phase==36 { expected=s.file_key }
        _=editor_tab_smoke_workspace_bar(a,expected)
        smoke_expect(a.source_view_content.title=="Record","Disclosures keep the working declaration selected")
        if phase==38 { editor_tab_smoke_expect_revealed(a) }
    case 41:
        smoke_expect(a.catalog_reveal_hovered && a.mouse_cursor==.POINTER,"The collapsed branch bar shows a clickable cursor")
    case 43:
        smoke_expect(a.source_view_content.title=="scroll_symbol_99" && strings.contains(a.catalog_browse_key,s.main.key),"Clicking the reveal bar preserves the active declaration and browsing selection")
        smoke_expect(text_get(&a.query)=="scroll_symbol" && a.hidden_catalog_kinds=={.Procedure},"Clicking the reveal bar preserves the search and kind filter")
        smoke_expect(a.catalog_filter_expanded.states[catalog_tree_path_key(.Directory,a.root)] && a.catalog_filter_expanded.states[s.file_key],"One click opens the whole path in the filtered tree")
        smoke_expect(catalog_tree_container(a).scroll.y>0,"Clicking the reveal bar scrolls to the off-screen declaration")
        _=editor_tab_smoke_workspace_bar(a,"")
        editor_tab_smoke_expect_revealed(a)
    case 45:
        smoke_expect(a.popup==.EditorTabMenu && a.tabs.menu_index==a.tabs.active && catalog_tree_container(a).scroll.y==0,"Right-clicking the active tab opens its menu while the Explorer is scrolled away")
    case 47:
        smoke_expect(a.popup==.None && a.source_view_content.title=="scroll_symbol_99" && catalog_tree_container(a).scroll.y>0,"The tab menu scrolls to the active declaration")
        smoke_expect(text_get(&a.query)=="scroll_symbol" && a.hidden_catalog_kinds=={.Procedure},"Tab reveal preserves the active filters")
        editor_tab_smoke_expect_revealed(a)
    case 48,51:
        smoke_expect(a.popup==.EditorTabMenu && a.tabs.menu_index==0 && a.tabs.active==1,"Right-clicking an inactive tab targets it without activating it")
    case 49:
        smoke_expect(a.popup==.None && a.tabs.active==1,"Clicking outside the tab menu dismisses it without selecting the tab beneath")
    case 53:
        smoke_expect(a.popup==.None && a.tabs.active==0 && a.source_view_content.title=="look_here","Revealing an inactive tab switches to its declaration")
        smoke_expect(text_get(&a.query)=="scroll_symbol" && a.hidden_catalog_kinds=={.Procedure} && strings.contains(a.catalog_browse_key,s.main.key),"Tab reveal preserves the filters and independent browsing selection")
        editor_tab_smoke_expect_revealed(a)
    }
}

editor_tab_smoke_hover_tab :: proc(a:^Editor,title:string) {
    bar:=ui.get_container(&a.ui,"Editor tabs")
    for command in a.ui.commands {
        label,ok:=command.variant.(ui.Command_Text)
        if ok && label.str==title && ui.contains(bar.rect,label.pos) {
            smoke_mouse({f32(label.pos.x+6),f32(label.pos.y+6)})
            return
        }
    }
    smoke_expect(false,fmt.tprintf("The %s tab is visible",title))
}

editor_tab_smoke_workspace_bar :: proc(a:^Editor,key:string) -> ui.Rect {
    body:=a.catalog_tree_area
    scroll:=catalog_tree_container(a).scroll.y
    expected_y:=-1
    for item,index in a.catalog_tree_cache.rows {
        if item.key==key {
            expected_y=int(body.y+a.ui.style.padding-scroll)+index*CATALOG_TREE_ROW_HEIGHT
            break
        }
    }
    count:=0
    bar:ui.Rect
    for draw in a.ui.commands {
        if rect,ok:=draw.variant.(ui.Command_Rect); ok && ui.contains(body,{rect.rect.x,rect.rect.y}) &&
            (rect.color==a.ui.style.colors[.ACCENT] || rect.color==a.ui.style.colors[.ACCENT_HOVER]) &&
            rect.rect.w==CATALOG_REVEAL_BAR_WIDTH && rect.rect.h==CATALOG_TREE_ROW_HEIGHT {
            count+=1
            bar=rect.rect
            smoke_expect(int(bar.y)==expected_y,"The teal bar marks the visible collapsed branch that contains the active declaration")
        }
    }
    smoke_expect(count==(0 if key=="" else 1),fmt.tprintf("Expected a bar only on %q (empty means none), found %d",key,count))
    return bar
}

editor_tab_smoke_expect_revealed :: proc(a:^Editor) {
    workspace:=catalog_workspace_selection(a)
    body:=a.catalog_tree_area
    for row in a.catalog_tree_cache.rows {
        if !catalog_workspace_row(a,row,workspace) { continue }
        for draw in a.ui.commands {
            label,ok:=draw.variant.(ui.Command_Text)
            if ok && label.str==row.label && ui.contains(body,label.pos) && ui.contains(draw.clip,label.pos) { return }
        }
    }
    smoke_expect(false,"The active Explorer row is scrolled into the visible viewport")
}
