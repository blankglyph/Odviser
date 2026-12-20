package main

import "core:fmt"
import "core:path/filepath"
import "core:strings"
import e "../engine"
import gfx "../desktop"
import ui "../ui"

DOCUMENTATION_TAB :: 3
DOCUMENTATION_FIELD :: "Symbol documentation"
DOCUMENTATION_READER :: "Rendered documentation"

// Keep the documentation pane following navigation. Other preview requests
// still switch away from transient compiler output and diagnostics.
source_preview :: proc(a:^Editor,line:=0) {
    a.source_scroll=line
    if a.source_tab!=DOCUMENTATION_TAB { a.source_tab=0 }
}

Documentation_Target :: struct { key,name,file:string }

// A package key alone conflates file-local imports and platform variants.
// File identities are made project-relative by the project encoder. Ordinals
// distinguish same-name declarations without tying them to line numbers.
documentation_target :: proc(file,name:string,kind:e.Catalog_Kind,detail:string,ordinal:int) -> Documentation_Target {
    if file=="" || name=="" || kind==.Package { return {} }
    context.allocator=context.temp_allocator
    path:=e.canonical_path(file)
    key:=fmt.tprintf("%s::symbol:%d:%s",path,ordinal,name)
    if kind==.Import { key=fmt.tprintf("%s::import:%s:%s",path,name,detail) }
    return {key,name,file}
}

entry_documentation_target :: proc(a:^Editor,entry:^e.Catalog_Entry) -> Documentation_Target {
    if entry==nil { return {} }
    ordinal:=0
    if a.catalog!=nil {
        for other in a.catalog.navigation.file_entries[entry.file] {
            if other.source.offset<entry.source.offset && other.name==entry.name && other.kind!=.Package && other.kind!=.Import { ordinal+=1 }
        }
    }
    return documentation_target(entry.source.file,entry.name,entry.kind,entry.signature,ordinal)
}

outline_documentation_target :: proc(symbols:[]Source_Outline_Symbol,index:int) -> Documentation_Target {
    if index<0 || index>=len(symbols) { return {} }
    s:=&symbols[index]
    if s.parent>=0 {
        parent:=outline_documentation_target(symbols,s.parent)
        if parent.key=="" { return {} }
        return {fmt.tprintf("%s:member:%s",parent.key,s.name),fmt.tprintf("%s.%s",parent.name,s.name),parent.file}
    }
    ordinal:=0
    for other in symbols[:index] {
        if other.parent<0 && other.name==s.name && other.catalog_kind!=.Import { ordinal+=1 }
    }
    return documentation_target(s.source.file,s.name,s.catalog_kind,s.detail,ordinal)
}

selected_documentation_target :: proc(a:^Editor) -> Documentation_Target {
    if a.view_mode==.Source && a.source_view_content.whole_file {
        if e.markdown_path(a.source_view_content.file) { return {} }
        outline:=&a.source_outline
        if outline.selected>0 { return outline_documentation_target(outline.symbols[:],outline.selected-1) }
        // Local bindings have definition links but deliberately stay out of Outline.
        loc:=a.source_location
        if loc.column>0 && loc.file==a.source_view_content.file {
            ensure_source_links(a)
            if !a.source_links.ready || a.source_links.catalog!=a.catalog { return {} }
            d:=a.source_links.targets[loc.offset]
            if d.binding_number>0 && d.source==loc {
                for symbol,i in outline.symbols {
                    if symbol.parent>=0 || symbol.source.offset>loc.offset || symbol.source.end_offset<=loc.offset { continue }
                    parent:=outline_documentation_target(outline.symbols[:],i)
                    key:=fmt.tprintf("%s:local:%d:%s",parent.key,d.binding_number,d.name)
                    return {key,fmt.tprintf("%s.%s",parent.name,d.name),parent.file}
                }
            }
        }
        return {}
    }
    selection:=current_view_selection(a)
    if selection.kind==.Container || selection.kind==.None { return {} }
    entry:=selected_catalog_entry(a)
    if entry==nil || entry.key!=selection.entry_key || entry.source!=selection.entry_source {
        entry=view_selection_entry(a,selection)
    }
    return entry_documentation_target(a,entry)
}

documentation_text :: proc(a:^Editor,key:string) -> string {
    for item in a.project.documentation { if item.key==key { return item.text } }
    return ""
}

set_documentation :: proc(a:^Editor,key,value:string) {
    if a.protected_project || key=="" || documentation_text(a,key)==value { return }
    context.allocator=document_allocator(a)
    a.dirty=true
    count_document_edit(a)
    for &item,i in a.project.documentation {
        if item.key!=key { continue }
        if value=="" { ordered_remove(&a.project.documentation,i) }
        else { item.text=strings.clone(value) }
        return
    }
    append(&a.project.documentation,e.Symbol_Documentation{strings.clone(key),strings.clone(value)})
}

documentation_action :: proc(a:^Editor,target:Documentation_Target) -> string {
    return "Edit documentation" if documentation_text(a,target.key)!="" else "Add documentation"
}

show_documentation :: proc(a:^Editor) {
    a.source_tab=DOCUMENTATION_TAB
    a.memory_view.lifetimes_selected=false
    a.documentation_focus=true
}

documentation_panel :: proc(a:^Editor) {
    ctx:=&a.ui
    focus:=a.documentation_focus
    a.documentation_focus=false
    target:=selected_documentation_target(a)
    if target.key=="" {
        a.documentation_editing=false
        a.documentation_id=0
        row(ctx,-1)
        ui.text(ctx,"Select a declaration or a symbol in the file outline to see its documentation.")
        return
    }
    id:=ui.get_id(ctx,target.key)
    if a.documentation_id!=id {
        ui.get_container(ctx,DOCUMENTATION_FIELD).scroll={}
        ui.get_container(ctx,DOCUMENTATION_READER).scroll={}
        a.documentation_id=id
        a.documentation_editing=false
    }
    if focus { a.documentation_editing=true }
    if a.protected_project { a.documentation_editing=false }
    label:=fmt.tprintf("%s  ·  %s",target.name,filepath.base(target.file))
    width:=ui.get_layout(ctx).body.w
    button_width:=max(ctx.text_width(ctx.style.font,"Read"),ctx.text_width(ctx.style.font,"Edit"),ctx.text_width(ctx.style.font,"Save"))+24
    label_width:=max(1,width-2*(button_width+ctx.style.spacing))
    ui.layout_row(ctx,{label_width,button_width,button_width},24)
    ui.heading(ctx,fit_text(label,f32(max(0,label_width-2*ctx.style.padding)),ui_font_size(ctx.style.heading_font),heading_font))
    if ui.action_button(ctx,"Read" if a.documentation_editing else "Edit",!a.protected_project) {
        a.documentation_editing=!a.documentation_editing
        // Focus next frame so the button click or Enter doesn't edit the text.
        ui.set_focus(ctx,0)
        a.documentation_focus=a.documentation_editing
    }
    save:=ui.action_button(ctx,"Save",!a.protected_project)
    row(ctx,-1)
    value:=documentation_text(a,target.key)
    if a.documentation_editing {
        if focus && a.popup==.None { ui.set_focus(ctx,id) }
        previous:=ctx.style.font
        ctx.style.font=ui.Font(SOURCE_VIEW_FONT_TAG)
        edited,result:=ui.multiline_textbox(ctx,DOCUMENTATION_FIELD,id,value,"Describe how this symbol works in Markdown…")
        ctx.style.font=previous
        if .CHANGE in result { set_documentation(a,target.key,edited) }
    } else {
        ui.begin_panel(ctx,DOCUMENTATION_READER)
        if value=="" {
            ui.text(ctx,"No documentation. Project metadata is unavailable." if a.protected_project else "Choose Edit to document this symbol in Markdown.")
        } else {
            doc:=documentation_markdown(&a.documentation_preview,value)
            layout:=cached_markdown_layout(ctx,a.documentation_preview.buffer,doc,ui.get_layout(ctx).body.w,ui.get_layout(ctx).container)
            _,_=ui.markdown_draw(ctx,layout)
        }
        ui.end_panel(ctx)
    }
    if save || ctx.focus_id==id && gfx.key_pressed(.S) && gfx.key_press_modifiers(.S).ctrl {
        a.status=save_editor(a,include_workspace=false)
        if a.status=="" { a.status="Documentation saved in .odviser" }
    }
}

// Delay opening until the Source or Outline window has ended, so a menu
// always has the same root ID regardless of which row opened it.
request_documentation_menu :: proc(a:^Editor,link:=0,state:=State_Request{}) {
    a.state_explorer.menu=state
    a.documentation_link=link
    a.documentation_menu.opened= -1
    a.popup=.DocumentationMenu
}

STATE_ACTION :: "Find state writers"

documentation_actions :: proc(a:^Editor,w,h:i32,label:string,enabled:bool) -> bool {
    items:=[2]Pointer_Action{{label,enabled},{STATE_ACTION,true}}
    if a.state_explorer.menu.parameter.entry!=nil { items[1].label=STATE_INPUT_ACTION }
    count:=1 if a.state_explorer.menu.file=="" else 2
    chosen:=pointer_action_list(a,&a.documentation_menu,w,h,items[:count])
    if chosen==2 { state_request(a,a.state_explorer.menu) }
    return chosen==1
}

documentation_menu_ui :: proc(a:^Editor,w,h:i32) {
    if a.documentation_menu.opened<0 {
        open_pointer_action_menu(a,&a.documentation_menu,.DocumentationMenu,gfx.Vector2(a.ui.mouse_pos))
    }
    if type_root_view(a) && a.state_explorer.menu.file!="" {
        if pointer_action_menu(a,&a.documentation_menu,w,h,STATE_ACTION,true) { state_request(a,a.state_explorer.menu) }
        return
    }
    if a.documentation_link>0 {
        links:=&a.source_links
        if !links.ready || links.catalog!=a.catalog { close_popup(a); return }
        d:=links.targets[a.documentation_link-1]
        if d.name=="" { close_popup(a); return }
        if documentation_actions(a,w,h,fmt.tprintf("Document %s",d.name),!a.protected_project) {
            source_follow_definition(a,d)
            if a.source_view_content.whole_file && a.source_location==d.source { show_documentation(a) }
        }
        return
    }
    target:=selected_documentation_target(a)
    if documentation_actions(a,w,h,documentation_action(a,target),target.key!="" && !a.protected_project) {
        show_documentation(a)
    }
}

// Prefer a declaration under the pointer, then a reference, then the enclosing
// declaration. Clicking inside a file must keep its tab and scroll position.
source_symbol_pointer :: proc(a:^Editor,line,offset:int,word:string,right:bool) {
    state:State_Request
    if right && word!="" && offset>=0 && strings.has_suffix(a.source_view_content.file,".odin") {
        state={file=a.source_view_content.file,offset=offset,parameter=state_source_input(a,a.source_view_content.file,offset)}
    }
    hit,owner:= -1,-1
    for s,i in a.source_outline.symbols {
        loc:=s.source
        inside:=loc.offset<=offset && offset<loc.end_offset
        if loc.line==line {
            if loc.offset==offset || inside && word==s.name {
                hit=i
                if word==s.name { break }
            }
            if owner<0 || s.parent>=0 { owner=i }
        }
        if inside { owner=i }
    }
    if right && hit<0 && word!="" && a.source_links.ready && a.source_links.catalog==a.catalog {
        d:=a.source_links.targets[offset]
        if d.kind=="Package" {
            // The navigation link points to the package, but the documentation
            // belongs to this file's import, including an explicit alias.
            for s,i in a.source_outline.symbols {
                if s.catalog_kind==.Import && s.name==word { hit=i; break }
            }
        } else if d.name!="" && (a.source_view_content.whole_file || d.source!=a.source_view_selection.entry_source) {
            request_documentation_menu(a,offset+1,state)
            return
        }
    }
    if hit<0 { hit=owner }
    if hit>=0 { source_outline_jump(a,hit,reveal=false) }
    if right { request_documentation_menu(a,state=state) }
}
