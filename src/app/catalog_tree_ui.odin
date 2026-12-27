package main

import "core:fmt"
import "core:mem"
import "core:reflect"
import "core:strings"
import e "../engine"
import ui "../ui"
import gfx "../desktop"

CATALOG_TREE_ROW_HEIGHT :: 22
CATALOG_TREE_INDENT :: 14
CATALOG_TREE_DISCLOSURE_WIDTH :: 18
Catalog_Kinds :: bit_set[e.Catalog_Kind]
ALL_CATALOG_KINDS :: ~Catalog_Kinds{}

draw_tree_guides :: proc(ctx:^ui.Context,origin_x:i32,disclosure:ui.Rect) {
    // Anchor guides to their ancestor columns even when the row's indent is clamped.
    for offset:=i32(0); offset+CATALOG_TREE_INDENT<=disclosure.x-origin_x; offset+=CATALOG_TREE_INDENT {
        x:=origin_x+offset+disclosure.w/2
        ui.draw_rect(ctx,{x,disclosure.y,1,disclosure.h},ctx.style.colors[.BORDER])
    }
}

catalog_kind_checkboxes :: proc(a:^Editor) {
    ctx:=&a.ui
    height :: 18
    cell_width:=height+ctx.style.padding+ctx.text_width(ctx.style.font,"Procedure")
    count:=clamp((ui.get_layout(ctx).body.w+ctx.style.spacing)/(cell_width+ctx.style.spacing),1,3)
    columns(ctx,count,height)
    all:=a.hidden_catalog_kinds=={}
    mixed:=!all && a.hidden_catalog_kinds!=ALL_CATALOG_KINDS
    if .CHANGE in ui.checkbox(ctx,"All kinds",&all,mixed=mixed) {
        a.hidden_catalog_kinds={} if all else ALL_CATALOG_KINDS
    }
    for kind in e.Catalog_Kind {
        shown:=kind not_in a.hidden_catalog_kinds
        if .CHANGE in ui.checkbox(ctx,reflect.enum_string(kind),&shown) {
            if shown { a.hidden_catalog_kinds-={kind} } else { a.hidden_catalog_kinds+={kind} }
        }
    }
}

catalog_tree_filtering :: proc(a:^Editor) -> bool {
    if a.catalog==nil { return a.query.length>0 }
    return a.query.length>0 || a.filter_package.length>0 || a.filter_tag.length>0 || a.hidden_catalog_kinds!={} || a.favorite_only
}

// Look up the child panel from outside its parent's begin/end block.
catalog_tree_container :: proc(a:^Editor) -> ^ui.Container {
    ui.push_id(&a.ui,"Catalog"); defer ui.pop_id(&a.ui)
    return ui.get_container(&a.ui,"Source tree")
}

catalog_tree_icon :: proc(ctx:^ui.Context,kind:Catalog_Tree_Kind,r:ui.Rect,excluded:=false,path:="") {
    if kind==.Declaration { return }
    glyph:=FOLDER_GLYPH if kind==.Directory else FILE_GLYPH
    if kind==.File && e.markdown_path(path) { glyph={.MARKDOWN,ctx.style.colors[.ACCENT]} }
    if excluded { glyph.color=ctx.style.colors[.DISABLED_TEXT] }
    ui.draw_icon(ctx,glyph.icon,r,glyph.color)
}

catalog_tree_item_path :: proc(item:Catalog_Tree_Row) -> string {
    if item.kind==.Directory { return item.directory }
    return item.source_file
}

// Derive the active row from the current tab, independently of which canvas
// card is selected or which Explorer row the user last browsed.
catalog_workspace_selection :: proc(a:^Editor) -> View_Selection {
    if cleanup_tab_active(a) || state_page(a)!=nil { return {} }
    switch a.view_mode {
    case .Source:
        if a.source_view_content.whole_file {
            return {kind=.Container,path=a.source_view_content.file,container_kind=.File}
        }
        return a.source_view_selection
    case .Relationships:
        return declaration_view_selection(relationship_workspace_entry(a))
    case .VisualCode:
        if !a.viewing { return declaration_view_selection(view_selection_entry(a,{graph=a.active_graph})) }
        if a.body_entry_key!="" { return {kind=.Declaration,entry_key=a.body_entry_key,entry_source=a.body_source} }
        return {kind=.Declaration,entry_key=a.visual_code_root_key,entry_source=a.visual_code_root_source}
    }
    return {}
}

catalog_workspace_row :: proc(a:^Editor,item:Catalog_Tree_Row,selection:View_Selection) -> bool {
    if selection.kind==.Container {
        return item.kind==selection.container_kind && selection.path!="" && same_path(selection.path,catalog_tree_item_path(item))
    }
    if selection.entry_key=="" || item.kind==.File || item.entry_index<0 { return false }
    entry:=&a.catalog.entries[item.entry_index]
    return entry.key==selection.entry_key && entry.source.file==selection.entry_source.file && entry.source.offset==selection.entry_source.offset
}

catalog_tree_browse :: proc(a:^Editor,item:Catalog_Tree_Row) {
    if a.catalog_browse_key==item.key { return }
    allocator:=mem.dynamic_arena_allocator(&a.session_arena)
    a.catalog_browse_key=strings.clone(item.key,allocator)
    a.catalog_browse_directory=""
    if item.kind==.Directory { a.catalog_browse_directory=strings.clone(item.directory,allocator) }
}

catalog_browse_parent :: proc(a:^Editor) -> string {
    if a.catalog_browse_directory!="" { return a.catalog_browse_directory }
    if a.catalog_browse_key=="" && a.explorer_selected_kind==.Directory && a.explorer_selected_path!="" {
        return a.explorer_selected_path
    }
    return a.root
}

CATALOG_BROWSE_BACKGROUND :: ui.Color{57,50,82,255}
CATALOG_BROWSE_MARK :: ui.Color{175,151,226,255}
CATALOG_REVEAL_BAR_WIDTH :: i32(4)

catalog_tree_row_background :: proc(ctx:^ui.Context,rect:ui.Rect,active,browsed,focused:bool) {
    if active {
        ui.draw_rect(ctx,rect,ctx.style.colors[.SELECTION_BG])
        // Keep both roles visible when the active tab and browsing row coincide.
        if browsed { ui.draw_surface(ctx,{rect.x+rect.w-10,rect.y+(rect.h-6)/2,6,6},CATALOG_BROWSE_MARK,3) }
    } else if browsed {
        ui.draw_rect(ctx,rect,CATALOG_BROWSE_BACKGROUND)
    } else {
        ui.list_row_background(ctx,rect,false,false)
    }
    if focused && !browsed { ui.draw_box(ctx,rect,ctx.style.colors[.SECONDARY_TEXT]) }
}

catalog_tree_selection :: proc(a:^Editor,item:Catalog_Tree_Row) -> View_Selection {
    if item.exclusion!=.None { return {} }
    if item.language!=.Odin {
        d:=foreign_tree_symbol(a.catalog,item.language,item.foreign_index)
        return {kind=.Container,container_kind=.File,path=item.source_file,source=d.source,name=d.name}
    }
    if item.kind==.Declaration { return declaration_view_selection(&a.catalog.entries[item.entry_index]) }
    selection:=View_Selection{kind=.Container,container_kind=item.kind,path=catalog_tree_item_path(item)}
    if item.kind==.Directory && item.entry_index>=0 {
        entry:=&a.catalog.entries[item.entry_index]
        selection.entry_key=entry.key; selection.entry_source=entry.source
    }
    return selection
}

catalog_open_selection :: proc(a:^Editor,selection:View_Selection,entry:^e.Catalog_Entry) {
    // Keep the State results and their source preview together.
    if state_page(a)!=nil { request_explorer_tab(a,selection); return }
    if d,ok:=foreign_tree_destination(a,selection); ok { source_follow_definition(a,d); return }
    if selection.kind==.Container {
        select_catalog_container(a,selection.container_kind,selection.path,entry)
    } else if entry!=nil {
        a.explorer_selected_path=""
        if call_path_active(a) && e.call_path_procedure(entry) { start_call_query(a,entry) }
        else if a.explore_only || a.view_mode==.Relationships { focus_declaration(a,entry) }
        else { select_catalog_declaration(a,entry) }
    }
}

catalog_tree_select :: proc(a:^Editor,item:Catalog_Tree_Row) {
    selection:=catalog_tree_selection(a,item)
    if selection.kind==.None { return }
    if cleanup_tab_active(a) || a.catalog==nil && len(a.tabs.items)>0 && a.tabs.items[a.tabs.active].workspace_tab!=nil {
        request_explorer_tab(a,selection); return
    }
    catalog_open_selection(a,selection,view_selection_entry(a,selection))
}

catalog_tree_keyboard :: proc(a:^Editor,tree:[]Catalog_Tree_Row,expanded:^Catalog_Tree_Expansion,cnt:^ui.Container,tree_id:ui.Id) {
    ctx:=&a.ui
    if a.popup!=.None || !(ctx.focus_id==tree_id || ctx.focus_id==0 && ui.hot(ctx,cnt.body)) { return }
    if .CTRL in ctx.key_down_bits || .ALT in ctx.key_down_bits { return }
    key:gfx.KeyboardKey
    for candidate in ([]gfx.KeyboardKey{.UP,.DOWN,.LEFT,.RIGHT,.RETURN}) {
        if gfx.key_pressed(candidate) { key=candidate; break }
    }
    if key==nil { return }
    index:=-1
    workspace:=catalog_workspace_selection(a)
    for item,i in tree {
        if item.key==a.catalog_browse_key { index=i; break }
        if index<0 && catalog_workspace_row(a,item,workspace) { index=i }
    }
    if index<0 { index=0 } else {
        item:=tree[index]
        #partial switch key {
        case .UP: index=max(0,index-1)
        case .DOWN: index=min(len(tree)-1,index+1)
        case .LEFT:
            if item.expanded { toggle_catalog_tree_branch(expanded,item); return }
            if item.depth==0 { return }
            for index>0 && tree[index].depth>=item.depth { index-=1 }
        case .RIGHT:
            if !item.has_children { return }
            if !item.expanded { toggle_catalog_tree_branch(expanded,item); return }
            if index+1>=len(tree) || tree[index+1].depth<=item.depth { return }
            index+=1
        }
    }
    catalog_tree_browse(a,tree[index])
    if key==.RETURN { catalog_tree_select(a,tree[index]) }
    top:=i32(index)*CATALOG_TREE_ROW_HEIGHT
    bottom:=top+CATALOG_TREE_ROW_HEIGHT+2*ctx.style.padding
    if top<cnt.scroll.y { cnt.scroll.y=top }
    else if bottom>cnt.scroll.y+cnt.body.h { cnt.scroll.y=max(0,bottom-cnt.body.h) }
}

catalog_tree_ui :: proc(a:^Editor) {
    ctx:=&a.ui
    filter_hash:=catalog_tree_filter_signature(a)
    available:=max(i32(1),ui.get_layout(ctx).body.h-ui.get_layout(ctx).next_row)
    row(ctx,available); area:=ui.layout_next(ctx)
    cnt:=ui.get_container(ctx,"Source tree")
    if a.catalog_reset_scroll || a.catalog_filter_hash!=filter_hash {
        if a.catalog_filter_hash!=filter_hash { clear_catalog_tree_expansion(&a.catalog_filter_expanded) }
        cnt.scroll={}; a.catalog_scroll=0; a.catalog_reset_scroll=false; a.catalog_filter_hash=filter_hash
    }
    filtering:=catalog_tree_filtering(a); expanded:=&a.catalog_expanded
    if filtering { expanded=&a.catalog_filter_expanded }
    workspace:=catalog_workspace_selection(a)
    expand_reveal:^Catalog_Tree_Expansion
    if a.catalog_reveal_workspace {
        if a.catalog_revealed_workspace!=workspace {
            a.catalog_revealed_workspace=own_view_selection(a,workspace)
        }
        expand_reveal=expanded
        if ctx.autoscroll.target==cnt { ctx.autoscroll={} }
    } else if a.catalog_revealed_workspace!=workspace {
        a.catalog_revealed_workspace={}
    }
    tree:=cached_catalog_tree(a,expanded,filtering,a.catalog_revealed_workspace,expand_reveal)
    if a.catalog!=nil && a.explorer_reveal_path!="" {
        for item,index in tree { if same_path(item.source_file,a.explorer_reveal_path) || item.directory!="" && same_path(item.directory,a.explorer_reveal_path) { cnt.scroll.y=max(i32(0),i32(index)*CATALOG_TREE_ROW_HEIGHT-area.h/3); break } }
        a.explorer_reveal_path=""
    }
    // Supply the full height before drawing only the visible rows.
    cnt.content_size={max(0,area.w-ctx.style.padding*2-ctx.style.scrollbar_size),i32(max(1,len(tree)))*CATALOG_TREE_ROW_HEIGHT}
    cnt.scroll.x=0
    if a.catalog_reveal_workspace {
        a.catalog_reveal_workspace=false
        for item,index in tree {
            if !catalog_workspace_row(a,item,workspace) { continue }
            top:=i32(index)*CATALOG_TREE_ROW_HEIGHT+ctx.style.padding
            if top<cnt.scroll.y || top+CATALOG_TREE_ROW_HEIGHT>cnt.scroll.y+area.h {
                limit:=max(0,cnt.content_size.y+2*ctx.style.padding-area.h)
                cnt.scroll.y=clamp(top-area.h/3,0,limit)
            }
            break
        }
    }
    ui.layout_set_next(ctx,area,false); ui.begin_panel(ctx,"Source tree")
    defer {
        ui.end_panel(ctx)
        cnt.content_size={max(0,cnt.body.w-ctx.style.padding*2),i32(max(1,len(tree)))*CATALOG_TREE_ROW_HEIGHT}
    }
    a.catalog_tree_area=cnt.body; a.catalog_scroll=int(cnt.scroll.y/CATALOG_TREE_ROW_HEIGHT)
    if len(tree)==0 {
        message:="No matching declarations"
        if a.catalog==nil { message="Searching filenames…" if a.catalog_tree_cache.preview.worker!=nil else "No matching files or folders" }
        row(ctx,22); ui.label(ctx,message); return
    }
    tree_id:=ui.get_id(ctx,"tree navigation")
    if .LEFT in ctx.mouse_pressed_bits && !ui.pressed_over(ctx,cnt.body) && ctx.focus_id==tree_id {
        ui.set_focus(ctx,0)
    }
    ui.register_focus(ctx,tree_id,cnt.body)
    catalog_tree_keyboard(a,tree[:],expanded,cnt,tree_id)
    workspace=catalog_workspace_selection(a)
    collapsed_key:=catalog_tree_collapsed_workspace_key(a,workspace,expanded.states,filtering)
    layout:=ui.get_layout(ctx).body
    first:=max(0,int((cnt.scroll.y-ctx.style.padding)/CATALOG_TREE_ROW_HEIGHT))
    last:=min(len(tree),first+int(cnt.body.h/CATALOG_TREE_ROW_HEIGHT)+3)
    mouse:=gfx.mouse_position()
    clip:=gfx.Rectangle{f32(cnt.body.x),f32(cnt.body.y),f32(cnt.body.w),f32(cnt.body.h)}
    for index in first..<last {
        item:=tree[index]
        rect:=ui.Rect{layout.x,layout.y+i32(index)*CATALOG_TREE_ROW_HEIGHT,layout.w,CATALOG_TREE_ROW_HEIGHT}
        indent:=min(i32(item.depth)*CATALOG_TREE_INDENT,max(0,rect.w-54))
        disclosure:=ui.Rect{rect.x+indent,rect.y,CATALOG_TREE_DISCLOSURE_WIDTH,rect.h}
        icon:=ui.Rect{disclosure.x+disclosure.w,rect.y+(rect.h-16)/2,16,16}
        active:=catalog_workspace_row(a,item,workspace)
        browsed:=item.key==a.catalog_browse_key
        focused:=ctx.focus_id==tree_id && (browsed || a.catalog_browse_key=="" && active)
        hides_active:=!active && item.has_children && !item.expanded && item.key==collapsed_key
        catalog_tree_row_background(ctx,rect,active,browsed,focused)
        reveal_clicked:=false
        if hides_active {
            bar:=ui.Rect{rect.x,rect.y,min(rect.w,CATALOG_REVEAL_BAR_WIDTH),rect.h}
            color:=ctx.style.colors[.ACCENT]
            if a.popup==.None {
                // Include the left padding in the hit target. The disclosure
                // arrow keeps its separate one-level expand/collapse action.
                hit:=ui.Rect{cnt.body.x,bar.y,bar.x+bar.w-cnt.body.x,bar.h}
                id:=ui.get_id(ctx,"Reveal active Explorer item")
                a.catalog_reveal_hovered=ui.hot(ctx,hit)
                reveal_clicked=ui.button_pressed(ctx,id,hit)
                if a.catalog_reveal_hovered || ctx.focus_id==id { color=ctx.style.colors[.ACCENT_HOVER] }
                if reveal_clicked {
                    a.catalog_reveal_workspace=true
                    a.catalog_click_key=""
                }
            }
            ui.draw_rect(ctx,bar,color)
        }
        draw_tree_guides(ctx,rect.x,disclosure)
        if item.has_children {
            arrow:=ui.Icon.EXPANDED if item.expanded else ui.Icon.COLLAPSED
            ui.draw_icon(ctx,arrow,disclosure,ctx.style.colors[.TEXT])
        }
        label:=item.label
        clicked:=!reveal_clicked && ui.pressed_over(ctx,rect)
        if clicked { ui.set_focus(ctx,tree_id) }
        disclosure_clicked:=clicked && item.has_children && ui.contains(disclosure,ctx.press_point)
        twice:=clicked && gfx.mouse_click_count(.LEFT)==2 && a.catalog_click_key==item.key
        if clicked && !disclosure_clicked {
            catalog_tree_browse(a,item)
            a.catalog_click_key=a.catalog_browse_key
        } else if disclosure_clicked { a.catalog_click_key="" }
        if item.language!=.Odin {
            glyph:=catalog_symbol_icon(foreign_tree_kind(a.catalog,item.language,item.foreign_index))
            ui.draw_icon(ctx,glyph.icon,icon,glyph.color)
            if clicked && gfx.mouse_press_modifiers(.LEFT).ctrl { request_explorer_tab(a,catalog_tree_selection(a,item)) }
            else if twice || clicked && gfx.mouse_press_modifiers(.LEFT).alt { catalog_tree_select(a,item) }
        } else if item.kind==.Declaration {
            entry:=&a.catalog.entries[item.entry_index]
            glyph:=catalog_symbol_icon(entry.kind)
            ui.draw_icon(ctx,glyph.icon,icon,glyph.color)
            if entry.conditional { label=fmt.tprintf("[when] %s",label) }
            else if !entry.active { label=fmt.tprintf("[off] %s",label) }
            g:=current_graph(a)
            can_drag:=a.popup==.None && a.view_mode==.VisualCode && !a.explore_only && g!=nil && !g.read_only && entry.callable
            if clicked {
                if gfx.mouse_press_modifiers(.LEFT).ctrl { request_explorer_tab(a,catalog_tree_selection(a,item)) }
                else if twice || gfx.mouse_press_modifiers(.LEFT).alt {
                    a.drag_catalog=false
                    catalog_tree_select(a,item)
                }
                else if can_drag { a.drag_catalog=true; a.drag_key=strings.clone(entry.key) }
            }
            // A release over the row ends the drag without opening it.
            if a.drag_catalog && a.drag_key==entry.key && ui.released_over(ctx,rect) { a.drag_catalog=false }
        } else {
            catalog_tree_icon(ctx,item.kind,icon,item.exclusion!=.None,item.source_file)
            if item.exclusion!=.None { label=fmt.tprintf("%s  (excluded)",label) }
            if clicked {
                if disclosure_clicked { toggle_catalog_tree_branch(expanded,item) }
                else if item.kind==.Directory {
                    if twice {
                        if item.has_children { toggle_catalog_tree_branch(expanded,item) }
                    } else if item.directory!="" && item.exclusion==.None {
                        if gfx.mouse_press_modifiers(.LEFT).ctrl { request_explorer_tab(a,catalog_tree_selection(a,item)) }
                        else if !active { catalog_tree_select(a,item) }
                        // Opening a container clears the previous click. Keep this
                        // press so a second one can still toggle the same folder.
                        a.catalog_click_key=a.catalog_browse_key
                    }
                }
                else if item.kind==.File && item.exclusion==.None && gfx.mouse_press_modifiers(.LEFT).ctrl { request_explorer_tab(a,catalog_tree_selection(a,item)) }
                else if twice || gfx.mouse_press_modifiers(.LEFT).alt { catalog_tree_select(a,item) }
            }
        }
        label_rect:=ui.Rect{icon.x+icon.w,rect.y,max(0,rect.x+rect.w-icon.x-icon.w),rect.h}
        ui.draw_control_text(ctx,fit_text(label,f32(label_rect.w-2*ctx.style.padding),ui_font_size(ctx.style.font)),label_rect,.DISABLED_TEXT if item.exclusion!=.None else .TEXT)
        if a.popup==.None && ui.hot(ctx,rect) && gfx.mouse_released(.RIGHT) {
            path:=catalog_tree_item_path(item)
            if path!="" {
                catalog_tree_browse(a,item)
                explorer_open_context_menu(a,path,.Directory if item.kind==.Directory else .File,mouse,catalog_tree_selection(a,item))
            }
        }
    }
    if a.popup==.None && gfx.mouse_released(.RIGHT) && gfx.contains(mouse,clip) {
        // Empty Explorer space uses the same creation destination as its New
        // file/directory buttons: the selected folder, otherwise the root.
        explorer_open_context_menu(a,catalog_browse_parent(a),.Directory,mouse)
    }
}
