package main

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:os"
import "core:mem"
import "core:strconv"
import "core:sync"
import e "../engine"
import gfx "../desktop"
import ui "../ui"

input_controls :: proc(ctx:^ui.Context) {
    mouse:=gfx.mouse_position(); ui.input_mouse_move(ctx,i32(mouse.x),i32(mouse.y))
    buttons:=[3]gfx.MouseButton{.LEFT,.RIGHT,.MIDDLE}; mb:=[3]ui.Mouse{.LEFT,.RIGHT,.MIDDLE}
    for button,i in buttons {
        if gfx.mouse_pressed(button) { p:=gfx.press_position(button); ui.input_mouse_down(ctx,i32(p.x),i32(p.y),mb[i],gfx.mouse_click_count(button)) }
        if gfx.mouse_released(button) { p:=gfx.release_position(button); ui.input_mouse_up(ctx,i32(p.x),i32(p.y),mb[i]) }
        if gfx.mouse_down(button) { ctx.mouse_down_bits+={mb[i]} } else { ctx.mouse_down_bits-={mb[i]} }
    }
    wheel:=gfx.mouse_wheel_delta()
    ui.input_scroll(ctx,i32(wheel.x*28),i32(-wheel.y*28))
    keys:=[?]gfx.KeyboardKey{.LSHIFT,.LCTRL,.LALT,.BACKSPACE,.DELETE,.RETURN,.LEFT,.RIGHT,.HOME,.END,.A,.X,.C,.V,.RSHIFT,.RCTRL,.RALT,.SPACE,.ESCAPE,.W,.Z,.Y,.UP,.DOWN,.KP_ENTER}
    mk:=[len(keys)]ui.Key{.SHIFT,.CTRL,.ALT,.BACKSPACE,.DELETE,.RETURN,.LEFT,.RIGHT,.HOME,.END,.A,.X,.C,.V,.SHIFT,.CTRL,.ALT,.SPACE,.ESCAPE,.W,.Z,.Y,.UP,.DOWN,.RETURN}
    for key,i in keys {
        if gfx.key_pressed(key) {
            ui.input_key_down(ctx,mk[i])
            mods:=gfx.key_press_modifiers(key)
            ctx.key_modifiers[mk[i]]={mods.ctrl,mods.shift,mods.alt}
        }
        if gfx.key_released(key) { ui.input_key_up(ctx,mk[i]) }
    }
    for modifier,i in ([3]ui.Key{.SHIFT,.CTRL,.ALT}) {
        if gfx.key_down(keys[i]) || gfx.key_down(keys[14+i]) { ctx.key_down_bits+={modifier} }
    }
    ui.input_text(ctx,gfx.typed_text())
}
render_controls :: proc(commands:[]ui.Draw_Item) {
    previous:ui.Rect
    for command,i in commands {
        r:=command.clip
        if i==0 || r!=previous { gfx.set_clip(r.x,r.y,r.w,r.h); previous=r }
        switch cmd in command.variant {
        case ui.Command_Rect:
            r:=cmd.rect; color:=transmute(gfx.Color)cmd.color
            if cmd.corner==0 { gfx.rect_i(r.x,r.y,r.w,r.h,color) }
            else { gfx.fill_surface({f32(r.x),f32(r.y),f32(r.w),f32(r.h)},f32(cmd.corner),color) }
        case ui.Command_Image:
            r:=cmd.rect
            gfx.draw_diagram(cmd.texture,{f32(r.x),f32(r.y),f32(r.w),f32(r.h)})
        case ui.Command_Triangle:
            p:=cmd.points
            gfx.triangle({f32(p[0].x),f32(p[0].y)},{f32(p[1].x),f32(p[1].y)},{f32(p[2].x),f32(p[2].y)},transmute(gfx.Color)cmd.color)
        case ui.Command_Wire: gfx.wire(cmd.from,cmd.to,cmd.width,transmute(gfx.Color)cmd.color,cmd.dashed)
        case ui.Command_Text: gfx.draw_text(ui_font_face(cmd.font),cmd.str,{f32(cmd.pos.x),f32(cmd.pos.y)},f32(ui_font_size(cmd.font)),transmute(gfx.Color)cmd.color)
        case ui.Command_Icon:
            r:=cmd.rect; c:=transmute(gfx.Color)cmd.color
            center:=gfx.Vector2{f32(r.x)+f32(r.w)/2,f32(r.y)+f32(r.h)/2}
            half:=f32(min(r.w,r.h))/6
            switch cmd.id {
            case .NONE:
            case .CLOSE:
                gfx.line(center-gfx.Vector2{half,half},center+gfx.Vector2{half,half},2,c)
                gfx.line(center+gfx.Vector2{-half,half},center+gfx.Vector2{half,-half},2,c)
            case .PLUS:
                span:=min(f32(6),f32(min(r.w,r.h))/2)
                gfx.line(center-gfx.Vector2{span,0},center+gfx.Vector2{span,0},2,c)
                gfx.line(center-gfx.Vector2{0,span},center+gfx.Vector2{0,span},2,c)
            case .SEARCH:
                p:=center-gfx.Vector2{1.5,1.5}
                gfx.circle(p,5,c,inner_radius=3.5)
                gfx.line(p+gfx.Vector2{3,3},p+gfx.Vector2{7,7},1.8,c)
            case .MEMORY:
                // A memory chip on the same 16-pixel grid as declaration symbols.
                gfx.outline({center.x-5,center.y-4,10,8},1.5,c)
                for offset in ([3]f32{-3,0,3}) {
                    gfx.line(center+gfx.Vector2{offset,-7},center+gfx.Vector2{offset,-4},1.5,c)
                    gfx.line(center+gfx.Vector2{offset,4},center+gfx.Vector2{offset,7},1.5,c)
                }
            case .BRAND:
                // Two connected ports echo the graph at small icon sizes.
                a,b:=center+gfx.Vector2{-5,3},center+gfx.Vector2{5,-3}
                gfx.line(a,b,2,c)
                gfx.circle(a,3.5,c,inner_radius=1.5); gfx.circle(b,3.5,c,inner_radius=1.5)
            case .CHECK:
                span:=f32(min(r.w,r.h))*0.27
                elbow:=center+gfx.Vector2{-span/3,span*0.75}
                gfx.line(center+gfx.Vector2{-span,0},elbow,2,c)
                gfx.line(elbow,center+gfx.Vector2{span,-span*0.8},2,c)
            case .RADIO_OFF,.RADIO_ON:
                radius:=f32(min(r.w,r.h))/2-1
                gfx.circle(center,radius,c,inner_radius=radius-1.5)
                if cmd.id==.RADIO_ON { gfx.circle(center,radius*0.48,c) }
            case .COLLAPSED,.EXPANDED:
                gfx.disclosure_arrow(center,min(8,f32(min(r.w,r.h))*4/9),cmd.id==.EXPANDED,c)
            case .ARROW_LEFT,.ARROW_RIGHT:
                dx:=half/2 if cmd.id==.ARROW_RIGHT else -half/2
                tip:=center+gfx.Vector2{dx,0}
                gfx.stroke_path({center+gfx.Vector2{-dx,-half},tip,center+gfx.Vector2{-dx,half}},2,c)
            case .ARROW_UP,.ARROW_DOWN:
                dy:=half/2 if cmd.id==.ARROW_DOWN else -half/2
                tip:=center+gfx.Vector2{0,dy}
                gfx.stroke_path({center+gfx.Vector2{-half,-dy},tip,center+gfx.Vector2{half,-dy}},2,c)
            case .PROCEDURE,.OVERLOAD,.IMPORT,.TYPE,.CONSTANT,.GLOBAL,.FOREIGN,.FILE,.MARKDOWN,.FOLDER,.UNRESOLVED:
                size:=f32(min(r.w,r.h))
                draw_catalog_glyph({cmd.id,cmd.color},center-gfx.Vector2{size/2,size/2},size)
            }
        }
    }
}
widget_rect :: proc(r:gfx.Rectangle) -> ui.Rect { return {i32(r.x),i32(r.y),i32(r.width),i32(r.height)} }
panel :: proc(ctx:^ui.Context,name:string,r:gfx.Rectangle,scroll:=false,background:ui.Role=.WINDOW_BG) -> bool {
    rect:=ui.Rect{i32(r.x),i32(r.y),i32(r.width),i32(r.height)}; cnt:=ui.get_container(ctx,name); cnt.rect=rect
    flags:=ui.Options{.NO_CLOSE,.NO_RESIZE,.NO_TITLE}; if !scroll { flags+={.NO_SCROLL} }
    return ui.begin_window(ctx,name,rect,flags,background)
}
row :: proc(ctx:^ui.Context,height:i32=24) { ui.layout_row(ctx,[]i32{-1},height) }
columns :: proc(ctx:^ui.Context,count:i32,height:i32=24) { widths:[8]i32; width:=(ui.get_layout(ctx).body.w-(count-1)*ctx.style.spacing)/count; for i in 0..<count { widths[i]=width }; ui.layout_row(ctx,widths[:count],height) }

bordered_tab_width :: proc(ctx:^ui.Context,label:string) -> i32 { return max(68,ctx.text_width(ctx.style.font,label)+28) }
// How many rows bordered_tab_strip needs for these labels.
bordered_tab_rows :: proc(ctx:^ui.Context,labels:[]string,available:i32) -> int {
    rows:=0; x:i32
    for label,i in labels {
        width:=bordered_tab_width(ctx,label)
        if i==0 || x+width>available { rows+=1; x=0 }
        x+=min(width,available)+ctx.style.spacing
    }
    return rows
}

// Lay tabs out at their label widths and wrap them within the panel.
// Return the activated tab index, with -1 indicating no activation.
bordered_tab_strip :: proc(ctx:^ui.Context,group:string,labels:[]string,active:int,height:i32=26) -> int {
    ui.push_id(ctx,group); defer ui.pop_id(ctx)
    tabs:=make([]ui.Rect,len(labels),context.temp_allocator)
    defer delete(tabs,context.temp_allocator)
    strip:ui.Rect
    x:i32
    activated:=-1
    for label,i in labels {
        width:=bordered_tab_width(ctx,label)
        if i==0 || x+width>strip.x+strip.w {
            row(ctx,height)
            strip=ui.layout_next(ctx)
            x=strip.x
            ui.draw_rect(ctx,{strip.x,strip.y+strip.h-1,strip.w,1},ctx.style.colors[.BORDER])
        }
        r:=ui.Rect{x,strip.y,min(width,strip.w),strip.h}
        tabs[i]=r
        if ui.button_pressed(ctx,ui.get_id(ctx,uintptr(i)),r) { activated=i }
        x+=r.w+ctx.style.spacing
    }
    selected:=activated if activated>=0 else active
    for label,i in labels {
        r:=tabs[i]
        focused:=ctx.focus_id==ui.get_id(ctx,uintptr(i))
        draw_bordered_tab(ctx,r,label,i==selected,focused)
    }
    return activated
}

draw_bordered_tab :: proc(ctx:^ui.Context,r:ui.Rect,label:string,selected,focused:bool) {
    if r.w<=2 { return }
    hovered:=ui.hot(ctx,r)
    r:=r
    if !selected { r.y+=3; r.h-=3 }
    colors:=&ctx.style.colors
    border:=colors[.ACCENT if focused else .SPLITTER_LINE if selected || hovered else .BORDER]
    fill:=colors[.WINDOW_BG if selected else .BUTTON_HOVER if hovered else .PANEL_BG]
    ui.draw_tab_surface(ctx,r,border,fill,selected)
    title:=fit_text(label,f32(max(0,r.w-12)),ui_font_size(ctx.style.font))
    ui.draw_control_text(ctx,title,r,.TITLE_TEXT if selected else .TEXT if hovered || focused else .SECONDARY_TEXT,{.ALIGN_CENTER})
}

button :: proc(ctx:^ui.Context,label:string) -> bool { return .SUBMIT in ui.button(ctx,label) }
field :: proc(ctx:^ui.Context,label:string,text:^Text_Buffer) -> bool {
    row(ctx,18); ui.caption(ctx,label); row(ctx,26); return .CHANGE in ui.textbox(ctx,text.bytes[:],&text.length)
}
ui_id :: proc(ctx:^ui.Context,id:$T) { when T==string { ui.push_id(ctx,id) } else { ui.push_id(ctx,uintptr(id)) } }
parameters_text :: proc(list:[]e.Parameter) -> string {
    b:strings.Builder; old:=context.allocator; context.allocator=context.temp_allocator; defer {context.allocator=old}
    for param,i in list { if i>0 { strings.write_string(&b,", ") }; strings.write_string(&b,param.name); strings.write_string(&b,":"); strings.write_string(&b,param.type_name) }; return strings.to_string(b)
}
fill_settings :: proc(a:^Editor) {
    c:=a.project.config; text_set(&a.compiler,c.compiler); text_set(&a.odin_root,c.odin_root); text_set(&a.entry_package,c.entry_package); text_set(&a.working_dir,c.working_directory); text_set(&a.target,c.target)
    text_set(&a.roots,strings.join(c.library_roots[:],";",context.temp_allocator)); text_set(&a.defines,strings.join(c.defines[:],";",context.temp_allocator)); text_set(&a.arguments,strings.join(c.run_arguments[:],";",context.temp_allocator))
    b:strings.Builder; for col,i in c.collections { if i>0 { strings.write_string(&b,";") }; strings.write_string(&b,fmt.tprintf("%s=%s",col.name,col.path)) }; text_set(&a.collections,strings.to_string(b))
}
split_setting :: proc(text:string) -> [dynamic]string { result:[dynamic]string; for part in strings.split(text,";",context.temp_allocator) { s:=strings.trim_space(part); if s!="" { append(&result,strings.clone(s)) } }; return result }
toolbar_brand :: proc(ctx:^ui.Context) {
    r:=ui.layout_next(ctx)
    mark:=ui.Rect{r.x+4,r.y+(r.h-24)/2,24,24}
    ui.draw_surface(ctx,mark,ctx.style.colors[.ACCENT],5)
    ui.draw_icon(ctx,.BRAND,mark,ctx.style.colors[.ON_ACCENT])
    if r.w<90 { return }
    old:=ctx.style.font; ctx.style.font=ctx.style.heading_font
    ui.draw_control_text(ctx,"Odviser",{mark.x+mark.w+2,r.y,r.w-34,r.h},.TITLE_TEXT)
    ctx.style.font=old
}

reset_layout_button :: proc(a:^Editor) {
    g:=current_graph(a)
    if ui.action_button(&a.ui,"Reset layout",g!=nil && len(g.nodes)>0) { reset_node_layout(a) }
}

RELATIONSHIP_FILTER_LABELS :: [e.Relationship_Category]string{
    .Call="Calls", .Type="Types", .Data="Data", .Import="Imports", .Uncertain="Uncertain",
}
RELATIONSHIP_FILTER_HEIGHT :: 24
RELATIONSHIP_FILTER_COUNT :: len(RELATIONSHIP_FILTER_LABELS)+1
RELATIONSHIP_FILTER_ALL_LABEL :: "All"

Relationship_Filter_Layout :: struct {
    available:e.Relationship_Filter,
    categories:[RELATIONSHIP_FILTER_COUNT]e.Relationship_Category,
    widths:[RELATIONSHIP_FILTER_COUNT]i32,
    row_ends:[RELATIONSHIP_FILTER_COUNT]int,
    rows:int,
}

relationship_filter_layout :: proc(a:^Editor,workspace_width:f32) -> Relationship_Filter_Layout {
    if package_relationship_view(a) { return {} }
    ctx:=&a.ui
    width:=max(1,i32(workspace_width)-2*ctx.style.padding)
    available:=available_relationship_filters(a)
    layout:=Relationship_Filter_Layout{available=available}
    padding:=RELATIONSHIP_FILTER_HEIGHT+2*ctx.style.padding
    layout.widths[0]=min(width,padding+ctx.text_width(ctx.style.font,RELATIONSHIP_FILTER_ALL_LABEL))
    count:=1
    for label,category in RELATIONSHIP_FILTER_LABELS {
        if category not_in available { continue }
        layout.categories[count]=category
        layout.widths[count]=min(width,padding+ctx.text_width(ctx.style.font,label))
        count+=1
    }
    used:i32
    for cell,index in layout.widths[:count] {
        if used>0 && used+ctx.style.spacing+cell>width {
            layout.row_ends[layout.rows]=index
            layout.rows+=1
            used=0
        }
        if used>0 { used+=ctx.style.spacing }
        used+=cell
    }
    layout.row_ends[layout.rows]=count
    layout.rows+=1
    return layout
}

relationship_filter_controls :: proc(a:^Editor,layout:^Relationship_Filter_Layout) {
    ctx:=&a.ui
    active:=active_relationship_filters(a)
    filters:=active
    labels:=RELATIONSHIP_FILTER_LABELS
    colors:=RELATIONSHIP_COLORS
    enabled:=relationship_controls_available(a)
    start:=0
    for end in layout.row_ends[:layout.rows] {
        ui.layout_row(ctx,layout.widths[start:end],RELATIONSHIP_FILTER_HEIGHT)
        for index in start..<end {
            if index==0 {
                all:=filters==layout.available
                mixed:=filters!={} && !all
                if .CHANGE in ui.checkbox(ctx,RELATIONSHIP_FILTER_ALL_LABEL,&all,enabled,mixed) {
                    filters=layout.available if all else {}
                }
                continue
            }
            category:=layout.categories[index]
            checked:=category in filters
            if .CHANGE in ui.checkbox(ctx,labels[category],&checked,enabled,label_color=transmute(ui.Color)colors[category]) {
                if checked { filters+={category} } else { filters-={category} }
            }
        }
        start=end
    }
    if filters!=active { set_relationship_filters(a,filters) }
}

graph_header_extra_height :: proc(a:^Editor,width:f32) -> f32 {
    if a.view_mode!=.Relationships || call_path_active(a) { return 0 }
    rows:=relationship_filter_layout(a,width).rows
    return f32(rows)*f32(RELATIONSHIP_FILTER_HEIGHT+a.ui.style.spacing)
}

graph_header :: proc(a:^Editor) {
    ctx:=&a.ui; r:=a.graph_workspace; r.y=44+EDITOR_TAB_BAR_HEIGHT
    r.height=96+graph_header_extra_height(a,r.width)
    if panel(ctx,"Graph tabs",r) {
        if directory_view_active(a) {
            history_step:=directory_header(a)
            ui.end_window(ctx)
            if history_step!=0 { source_history_move(a,history_step) }
            return
        }
        modes:=[?]ui.Radio_Option(View_Mode){
            {value=.Relationships,label="Relationships",disabled=!main_menu_enabled(a,.Relationships)},
            {value=.VisualCode,label="Visual Code",disabled=!main_menu_enabled(a,.VisualCode)},
            {value=.Source,label="Source",disabled=!main_menu_enabled(a,.Source)},
        }
        if mode,activated:=ui.radio_group(ctx,"View mode",modes,a.view_mode); activated { switch_view_mode(a,mode) }
        if a.view_mode==.Source {
            content:=a.source_view_content
            ui.layout_row(ctx,[]i32{55,74,52,-1},24)
            history_step:=source_history_buttons(a)
            find_options:=ui.Options{.ALIGN_CENTER}
            if !content.available { find_options+={.NO_INTERACT} }
            if a.source_find.open && (!e.markdown_path(content.file) || a.markdown_raw) { find_options+={.PRIMARY} }
            find_clicked:=.SUBMIT in ui.button(ctx,"Find",opt=find_options)
            markdown:=content.available && e.markdown_path(content.file)
            if find_clicked && !markdown {
                a.source_find.open=!a.source_find.open
                a.source_find.focus=a.source_find.open
            }
            if content.available {
                relative,ok:=e.relative_path(a.root,content.file,context.temp_allocator); if !ok { relative=content.file }
                caption:=relative if markdown else fmt.tprintf("%s  /  %s",relative,content.title)
                ui.label(ctx,fit_text(caption,max(0,r.width-216),16))
            } else { ui.label(ctx,"Choose a file or declaration in the Explorer") }
            if markdown {
                ui.layout_row(ctx,{62,62,78,-1},24)
                read:=ui.tab_button(ctx,"Read",!a.markdown_raw)
                raw:=ui.tab_button(ctx,"Raw",a.markdown_raw)
                reload:=button(ctx,"Reload")
                ui.end_window(ctx)
                if history_step!=0 { source_history_move(a,history_step) }
                else if reload { reload_markdown(a) }
                else if find_clicked {
                    markdown_switch_mode(a,true)
                    a.source_find.open=!a.source_find.open; a.source_find.focus=a.source_find.open
                } else if read || raw { markdown_switch_mode(a,raw) }
                return
            }
            label :: "Definition links"
            links:=24+2*ctx.style.padding+ctx.text_width(ctx.style.font,label)
            if source_memory_available(a) {
                links=clamp(ui.get_layout(ctx).body.w-ctx.style.spacing-memory_button_width(ctx),24,links)
            }
            ui.layout_row(ctx,{links,-1},24)
            if .CHANGE in ui.checkbox(ctx,label,&a.definition_links_enabled) { a.persistence.workspace_dirty=true }
            if source_memory_available(a) { memory_mode_controls(a) }
            ui.end_window(ctx)
            if history_step!=0 { source_history_move(a,history_step) }
            return
        }
        if a.view_mode==.Relationships {
            packages:=package_relationship_view(a)
            label:="Show files" if packages else "Group by file"
            layout:=ui.get_layout(ctx)
            ui.layout_set_next(ctx,{layout.x,layout.row_y,layout.height+2*ctx.style.padding+ctx.text_width(ctx.style.font,label),layout.height},true)
            if packages {
                show:=!a.compact_packages
                if .CHANGE in ui.checkbox(ctx,label,&show,a.viewing) { set_package_compact(a,!show) }
            } else {
                grouped:=a.group_by_file
                if .CHANGE in ui.checkbox(ctx,label,&grouped,relationship_controls_available(a,grouping=true)) { set_relationship_file_grouping(a,grouped) }
            }
            if call_path_active(a) { call_path_header(a); ui.end_window(ctx); return }
            if packages { ui.layout_row(ctx,[]i32{88,-1},24) }
            else { ui.layout_row(ctx,[]i32{88,88,-1},24) }
            reset_layout_button(a)
            if !packages {
                entry:=relationship_workspace_entry(a)
                if ui.action_button(ctx,"Call paths",e.call_path_procedure(entry)) { start_call_query(a,entry) }
            }
            title:="Choose a declaration to explore"
            if relation_view(a) {
                title=a.view.name
                if a.relation_focus=="" {
                    if a.relation_overview { title="Project overview" }
                    else if packages { title="Project packages" }
                }
            }
            ui.label(ctx,short_text(title,50))
            filter_layout:=relationship_filter_layout(a,r.width)
            relationship_filter_controls(a,&filter_layout)
            body_width:=ui.get_layout(ctx).body.w
            depth_width:=i32(120)
            remaining:=body_width-3*ctx.style.spacing
            if !packages { remaining-=depth_width+ctx.style.spacing }
            back_label:="Back"
            back_width:=clamp((remaining-1)/3,1,65)
            if packages && a.relation_focus!="" {
                back_label="All packages"
                back_width=max(back_width,ctx.text_width(ctx.style.font,back_label)+2*ctx.style.padding)
            }
            button_width:=clamp((remaining-back_width-1)/2,1,65)
            label_width:=max(i32(1),remaining-back_width-2*button_width)
            widths:=[?]i32{back_width,label_width,button_width,button_width,depth_width}
            ui.layout_row(ctx,widths[:4] if packages else widths[:],24)
            if button(ctx,back_label) { go_parent(a) }
            if a.relation_focus!="" && a.catalog!=nil {
                entry:=e.catalog_entry(a.catalog,a.relation_focus); if entry!=nil { ui.label(ctx,fit_text(fmt.tprintf("Neighbors of %s.%s",package_display_name(a,entry),entry.name),f32(label_width),16)) } else { ui.label(ctx,fit_text("Focused relationships",f32(label_width),16)) }
            } else { ui.label(ctx,fit_text("Select to inspect relationships",f32(label_width),16)) }
            if button(ctx,"Fit all") { frame_graph(a,false) }
            if button(ctx,"Fit node") { frame_graph(a,true) }
            if !packages {
                depth:=ui.integer_stepper(ctx,"Depth",a.relation_depth,1,e.MAX_RELATION_DEPTH)
                if depth!=a.relation_depth { a.persistence.workspace_dirty=true; a.relation_depth=depth; reload_relationship_view(a) }
            }
            ui.end_window(ctx); return
        }
        if import_root_view(a) {
            ui.layout_row(ctx,[]i32{88,86,-1},24); visual_code_layout_controls(a)
            ui.label(ctx,fmt.tprintf("%s / Import definition",a.import_view.description.effective_alias))
            columns(ctx,2,24)
            if button(ctx,"Fit import") { frame_graph(a,false); a.view.zoom=min(1,a.view.zoom) }
            if button(ctx,"Open source") { open_source(a,a.import_view.description.source) }
            ui.end_window(ctx); return
        }
        if type_root_view(a) {
            ui.layout_row(ctx,[]i32{88,86,-1},24); visual_code_layout_controls(a)
            ui.label(ctx,fmt.tprintf("%s / %s definition",a.type_view.description.name,a.type_view.description.kind))
            columns(ctx,3,24)
            if button(ctx,"Back") { go_parent(a) }
            if button(ctx,"Fit type") { frame_graph(a,false); a.view.zoom=min(1,a.view.zoom) }
            if button(ctx,"Open source") { open_source(a,a.type_view.description.source) }
            ui.end_window(ctx); return
        }
        if a.explore_only || a.viewing {
            g:=current_graph(a); name:="Choose a procedure to explore"
            procedure_body:=g!=nil && strings.has_prefix(a.view_key,"body:")
            if g!=nil {
                name=g.name; scope:=e.scope_by_id(g,current_scope(a,g))
                if procedure_body && scope!=nil && scope.parent!=0 { name=fmt.tprintf("%s / %s",name,scope.name) }
            }
            ui.layout_row(ctx,[]i32{88,86,88,-1},24); visual_code_layout_controls(a)
            if ui.action_button(ctx,"Call paths",g!=nil && (procedure_body || procedure_root_view(a))) {
                entry:=visual_code_entry_identity(a,a.body_entry_key,a.body_source) if procedure_body else visual_code_entry_identity(a,a.visual_code_root_key,a.visual_code_root_source)
                start_call_query(a,entry); ui.end_window(ctx); return
            }
            ui.label(ctx,fit_text(fmt.tprintf("%s / Tab returns to parent",name),r.width-290,16))
            if procedure_body {
                available:=ui.get_layout(ctx).body.w-6*ctx.style.spacing
                controls:=min(memory_controls_width(ctx),max(memory_button_width(ctx)+28,available-6*64))
                col:=max(1,(available-controls)/6)
                ui.layout_row(ctx,{col,col,col,col,col,col,-1},24)
            } else { columns(ctx,6,24) }
            if button(ctx,"Back") { go_parent(a) }
            if button(ctx,"Procedure root") { open_procedure_root(a) }
            if button(ctx,"Fit all") { frame_graph(a,false) }
            if button(ctx,"Fit node") { frame_graph(a,true) }
            if button(ctx,"Arrange L-R") { arrange_procedure_flow(a) }
            if procedure_body { if button(ctx,"Variables") { a.popup=.Variables } } else { ui.label(ctx,"") }
            if procedure_body { memory_mode_controls(a) }
            ui.end_window(ctx); return
        }
        count:=max(1,min(5,int((r.width-262)/125))); a.tab_scroll=clamp(a.tab_scroll,0,max(0,len(a.project.graphs)-count))
        widths:[9]i32; widths[0]=88; widths[1]=86; widths[2]=28
        for i in 0..<count { widths[i+3]=max(1,i32((r.width-272)/f32(count))) }
        widths[count+3]=28; ui.layout_row(ctx,widths[:count+4],24)
        visual_code_layout_controls(a)
        if button(ctx,"<") { a.tab_scroll=max(0,a.tab_scroll-1) }
        for i in a.tab_scroll..<min(len(a.project.graphs),a.tab_scroll+count) { g:=a.project.graphs[i]; ui_id(ctx,g.id); if ui.tab_button(ctx,g.name,a.active_graph==g.id) { open_graph(a,g.id) }; ui.pop_id(ctx) }
        for i in len(a.project.graphs)..<count { ui.label(ctx,"") }
        if button(ctx,">") { a.tab_scroll=min(max(0,len(a.project.graphs)-count),a.tab_scroll+1) }
        row(ctx,24)
        g:=current_graph(a)
        if g!=nil {
            scope:=e.scope_by_id(g,current_scope(a,g)); label:=g.name; if scope!=nil { label=fmt.tprintf("%s / %s",g.name,scope.name) }
            for previous in a.navigation { caller:=e.graph_by_id(&a.project,previous.graph); if caller!=nil { label=fmt.tprintf("%s > %s",caller.name,label) } }
            fixed:=i32(65+48+48+80)+5*ctx.style.spacing
            breadcrumb:=max(1,ui.get_layout(ctx).body.w-fixed-memory_controls_width(ctx))
            ui.layout_row(ctx,[]i32{65,breadcrumb,48,48,80,-1},24)
            if button(ctx,"Parent") { go_parent(a) }
            ui.label(ctx,label)
            if button(ctx,"Body") { enter_selected(a,g,false) }; if button(ctx,"Else") { enter_selected(a,g,true) }
            if button(ctx,"Arrange L-R") { arrange_procedure_flow(a) }
            memory_mode_controls(a)
        } else { ui.label(ctx,"No active graph") }; ui.end_window(ctx)
    }
}
catalog_panel :: proc(a:^Editor,h:f32) {
    a.catalog_reveal_hovered=false
    ctx:=&a.ui
    if !panel(ctx,"Catalog",{0,44,max(0,a.left_width-ui.SPLITTER_WIDTH),h-68}) { return }; defer ui.end_window(ctx)
    explorer_heading(a)
    row(ctx,24); index_row:=ui.layout_next(ctx)
    showing_progress:=explorer_index_progress(a,index_row)
    placeholder:="Search files or folders" if a.catalog==nil else "Search name or package"
    row(ctx,28); _=ui.textbox_raw(ctx,a.query.bytes[:],&a.query.length,ui.get_id(ctx,"search"),ui.layout_next(ctx),placeholder,leading_icon=.SEARCH)
    if !a.explore_only && !a.protected_project {
        columns(ctx,2,24)
        if button(ctx,"New file") { explorer_create_under_selection(a,.File) }
        if button(ctx,"New directory") { explorer_create_under_selection(a,.Directory) }
    }
    row(ctx,24)
    was_open:=a.catalog_filters_open
    if ui.disclosure(ctx,"Filters",&a.catalog_filters_open) {
        kinds:=a.hidden_catalog_kinds
        catalog_kind_checkboxes(a)
        if kinds!=a.hidden_catalog_kinds { a.persistence.workspace_dirty=true }
        columns(ctx,2,18); ui.caption(ctx,"Package filter"); ui.caption(ctx,"Tag filter")
        columns(ctx,2,24)
        if .CHANGE in ui.textbox(ctx,a.filter_package.bytes[:],&a.filter_package.length) { a.persistence.workspace_dirty=true }
        if .CHANGE in ui.textbox(ctx,a.filter_tag.bytes[:],&a.filter_tag.length) { a.persistence.workspace_dirty=true }
        columns(ctx,2,24); changed:=.CHANGE in ui.checkbox(ctx,"Dependencies",&a.include_dependencies); changed = (.CHANGE in ui.checkbox(ctx,"Test files",&a.include_tests)) || changed
        columns(ctx,2,24); if .CHANGE in ui.checkbox(ctx,"Favorites",&a.favorite_only) { a.persistence.workspace_dirty=true }
        changed = (.CHANGE in ui.checkbox(ctx,"Inactive",&a.show_inactive)) || changed
        if changed { catalog_visibility_changed(a) }
        if !a.protected_project && (a.catalog!=nil || a.index_job!=nil) {
            row(ctx,24)
            scope:=a.catalog.analysis_settings.exclusions if a.catalog!=nil else a.index_job.config.exclusions
            if .CHANGE in ui.checkbox(ctx,"Include Git-ignored files",&scope.include_git_ignored) {
                set_analysis_exclusion(a,"",scope.include_git_ignored,.Include_Git_Ignored)
                return
            }
            ignore:=a.catalog.git_ignore if a.catalog!=nil else e.job_git_ignore(a.index_job)
            if ignore!=nil && ignore.unavailable {
                row(ctx,44)
                ui.text(ctx,"Git ignore rules unavailable. Scanning all other project files.")
            }
            row(ctx,24)
            if .CHANGE in ui.checkbox(ctx,"Exclude test files from analysis",&scope.tests) { set_analysis_exclusion(a,"",scope.tests); return }
        }
    }
    if was_open!=a.catalog_filters_open { a.persistence.workspace_dirty=true }
    if len(a.project.graphs)>0 && !a.explore_only && a.view_mode==.VisualCode {
        row(ctx,22); ui.heading(ctx,"Authored procedures")
        for g in a.project.graphs {
            row(ctx,24)
            ui_id(ctx,g.id)
            active:=!a.viewing && g.id==a.active_graph
            if ui.tab_button(ctx,fmt.tprintf("%s()",g.name),active) { open_graph(a,g.id) }
            ui.pop_id(ctx)
        }
    }
    if a.catalog==nil { if a.index_job!=nil { catalog_tree_ui(a) }; return }
    files:=a.catalog.file_count
    if idx:=a.catalog.ld_index; idx!=nil { files+=len(idx.files) }
    if idx:=a.catalog.asm_index; idx!=nil { files+=len(idx.files) }
    if idx:=a.catalog.c_index; idx!=nil {
        files+=len(idx.navigation.files)
        if !showing_progress && idx.incomplete && len(idx.diagnostics)>0 {
            row(ctx,44); ui.text(ctx,c_index_warning(idx))
        }
    }
    catalog_tree_ui(a)
    if !showing_progress {
        cache:=&a.catalog_tree_cache
        ui.draw_control_text(ctx,fmt.tprintf("%d declarations / %d indexed files",len(cache.matches)+cache.foreign_count,files),index_row,.SECONDARY_TEXT)
    }
}
catalog_matches :: proc(a:^Editor) -> [dynamic]int {
    matches:[dynamic]int; matches.allocator=context.temp_allocator
    if a.catalog==nil { return matches }
    for &entry,i in a.catalog.entries {
        if !catalog_visible(a,&entry) || entry.kind in a.hidden_catalog_kinds { continue }
        package_name:=package_display_name(a,&entry)
        if !e.fuzzy_match(text_get(&a.query),fmt.tprintf("%s.%s",package_name,entry.name)) || !e.fuzzy_match(text_get(&a.filter_package),package_name) { continue }
        annotation:^e.Annotation; for &an in a.project.annotations { if an.key==entry.key { annotation=&an; break } }
        if a.favorite_only && (annotation==nil || !annotation.favorite) || text_get(&a.filter_tag)!="" && (annotation==nil || !e.fuzzy_match(text_get(&a.filter_tag),annotation.tags)) { continue }; append(&matches,i)
    }
    return matches
}
catalog_visible :: proc(a:^Editor,entry:^e.Catalog_Entry) -> bool {
    return (a.include_dependencies || entry.project_source) && (a.include_tests || !entry.test_file) && (a.show_inactive || entry.active)
}
catalog_entry_index :: proc(a:^Editor,entry:^e.Catalog_Entry) -> int {
    if a.catalog==nil || entry==nil { return -1 }
    for &candidate,index in a.catalog.entries { if &candidate==entry { return index } }
    return -1
}
// Semantic relationship keys can identify imports in several files. Retain the
// actual catalog row for source inspection without changing those graph keys.
set_catalog_selected_entry :: proc(a:^Editor,entry:^e.Catalog_Entry) {
    a.catalog_selected_index=catalog_entry_index(a,entry)
    a.entry_key=""; if entry!=nil { a.entry_key=strings.clone(entry.key) }
}
selected_catalog_entry :: proc(a:^Editor) -> ^e.Catalog_Entry {
    if a.catalog==nil || a.entry_key=="" { return nil }
    if a.catalog_selected_index>=0 && a.catalog_selected_index<len(a.catalog.entries) {
        entry:=&a.catalog.entries[a.catalog_selected_index]
        if entry.key==a.entry_key { return entry }
    }
    entry:=e.catalog_entry(a.catalog,a.entry_key)
    a.catalog_selected_index=catalog_entry_index(a,entry)
    return entry
}
select_catalog_declaration :: proc(a:^Editor,entry:^e.Catalog_Entry) {
    _=apply_declaration_selection_mode(a,entry)
}
package_display_name :: proc(a:^Editor,entry:^e.Catalog_Entry) -> string {
    if entry.package_name!="" { return entry.package_name }
    if a.catalog!=nil { for candidate in a.catalog.entries { if candidate.package_path==entry.package_path && candidate.package_name!="" { return candidate.package_name } } }
    return entry.name
}
focus_declaration :: proc(a:^Editor,entry:^e.Catalog_Entry) {
    if entry==nil { return }
    if apply_declaration_selection_mode(a,entry) { return }
    if a.view_mode==.VisualCode { focus_visual_code_declaration(a,entry) }
    else if entry.kind==.Package { open_relations(a,.Import,entry.key) } else { open_overview(a,entry.key) }
    set_catalog_selected_entry(a,entry); a.inspect_id=0
}
browse_package :: proc(a:^Editor,entry:^e.Catalog_Entry) {
    text_set(&a.filter_package,package_display_name(a,entry)); text_set(&a.query,""); text_set(&a.filter_tag,""); a.hidden_catalog_kinds={}; a.favorite_only=false; a.catalog_reset_scroll=true
    focus_declaration(a,entry)
    if a.view_mode==.Relationships { set_status(a,"Browsing %s declarations. Select a declaration to explore its relationships.",package_display_name(a,entry)) }
    else { set_status(a,"Browsing %s declarations. Select a procedure to open its body in Visual Code.",package_display_name(a,entry)) }
}
open_declaration :: proc(a:^Editor,entry:^e.Catalog_Entry) {
    if entry==nil { return }
    _=apply_declaration_selection_mode(a,entry)
    if a.view_mode==.Source { return }
    if entry.kind==.Package { browse_package(a,entry) }
    else if a.view_mode==.Relationships { focus_declaration(a,entry) }
    else if entry.body==nil && entry.source.file!="" && a.viewing { open_source(a,entry.source) }
}
source_location_preview :: proc(a:^Editor,source:e.Source_Location) {
    ctx:=&a.ui; relative,_:=e.relative_path(a.root,source.file,context.temp_allocator); marker:=strings.last_index(relative,"/")
    if marker>=0 { row(ctx,20); ui.label(ctx,fit_text(relative[:marker+1],a.right_width-24,16)); relative=relative[marker+1:] }
    row(ctx,20); ui.label(ctx,fit_text(fmt.tprintf("%s:%d",relative,source.line),a.right_width-24,16))
}
source_file_button :: proc(a:^Editor,source:e.Source_Location) -> bool {
    if source.file=="" { return false }
    source_location_preview(a,source)
    row(&a.ui)
    clicked:=button(&a.ui,"Show source file")
    if clicked { request_source_file_tab(a,source) }
    return clicked
}
add_catalog_call :: proc(a:^Editor,key:string,pos:e.Vec2) {
    if a.catalog==nil { return }; entry:=e.catalog_entry(a.catalog,key); g:=current_graph(a); if entry==nil || g==nil || g.read_only || !entry.callable { a.status="Select a concrete callable procedure"; return }
    import_path,alias:="",""
    if e.canonical_path(e.join_path(a.root,g.package_dir))!=entry.package_path {
        alias=entry.package_name; import_path, _ = relative_import(e.join_path(a.root,g.package_dir),entry.package_path)
        for collection in a.project.config.collections { root:=e.canonical_path(e.resolve_path(a.root,collection.path)); if strings.has_prefix(entry.package_path,e.cat(root,"/")) { import_path=e.cat(collection.name,":",entry.package_path[len(root)+1:]) } }
        for name in ([]string{"core","vendor","base"}) { root:=e.canonical_path(e.join_path(a.project.config.odin_root,name)); if strings.has_prefix(entry.package_path,e.cat(root,"/")) { import_path=e.cat(name,":",entry.package_path[len(root)+1:]) } }
    }
    params:=e.qualified_parameters(a.catalog,entry,alias,entry.params[:]); results:=e.qualified_parameters(a.catalog,entry,alias,entry.results[:])
    checkpoint(a); id:=e.create_call(&a.project,g,pending_add_scope(a,g),pos,0,strings.clone(entry.name),params[:],results[:],strings.clone(import_path),strings.clone(alias)); finalize_add(a,id)
}
relative_import :: proc(from,to:string) -> (string,bool) { return e.relative_path(from,to) }
finalize_add :: proc(a:^Editor,id:e.Id) {
    id:=id
    g:=current_graph(a); if g==nil { return }
    if a.replace_id!=0 { replace_node(a,g,a.replace_id,id); id=a.replace_id; a.replace_id=0 }
    a.selected=id; clear(&a.selection); a.selection[id]=true; a.inspect_id=0; a.popup=.None
    if a.pending_node!=0 {
        pending:=e.node_by_id(g,a.pending_node); socket:=e.socket_by_id(pending,a.pending_socket,a.pending_output)
        if socket!=nil && socket.kind==.Execution {
            target:=e.node_by_id(g,id)
            if a.pending_output { for input in target.inputs { if input.kind==.Execution { a.status=e.connect(&a.project,g,a.pending_node,a.pending_socket,id,input.id); break } } }
            else if target.kind==.Branch { a.status=e.branch_set_join(&a.project,g,id,a.pending_node) }
            else { for output in target.outputs { if output.kind==.Execution { a.status=e.connect(&a.project,g,id,output.id,a.pending_node,a.pending_socket); break } } }
        } else if a.pending_output { choose_connection(a,g,a.pending_node,id) } else { choose_connection(a,g,id,a.pending_node) }
        a.pending_node=0; a.pending_socket=0; a.pending_output=false
    }
}
replace_node :: proc(a:^Editor,g:^e.Graph,old_id,new_id:e.Id) {
    old,new_node:=e.node_by_id(g,old_id),e.node_by_id(g,new_id); if old==nil || new_node==nil { return }
    if old.kind==.Entry || old.body_scope!=0 || new_node.body_scope!=0 { e.delete_node(g,new_id); a.status="Structured nodes cannot be replaced"; return }
    remap:=make(map[e.Id]e.Id,context.temp_allocator)
    for s in old.inputs { for n in new_node.inputs { if s.name==n.name && s.kind==n.kind && e.compatible(s.type_name,n.type_name) { remap[s.id]=n.id } } }
    for s in old.outputs { for n in new_node.outputs { if s.name==n.name && s.kind==n.kind && e.compatible(s.type_name,n.type_name) { remap[s.id]=n.id } } }
    copy_node:=new_node^; copy_node.id=old_id; copy_node.scope=old.scope; copy_node.position=old.position; copy_node.layout_origin=old.layout_origin; old^=copy_node
    for &l in g.links { if l.from_node==old_id { if remap[l.from_socket]!=0 { l.from_socket=remap[l.from_socket] } else { l.broken=true } }; if l.to_node==old_id { if remap[l.to_socket]!=0 { l.to_socket=remap[l.to_socket] } else { l.broken=true } } }
    for n,i in g.nodes { if n.id==new_id { ordered_remove(&g.nodes,i); break } }
}
declaration_inspector :: proc(a:^Editor,entry:^e.Catalog_Entry) {
    ctx:=&a.ui
    row(ctx,28); ui.label(ctx,entry.name)
    row(ctx,22); ui.label(ctx,fmt.tprintf("%v  /  %s",entry.kind,package_display_name(a,entry)))
    if entry.kind==.Package {
        relative,_:=e.relative_path(a.root,entry.package_path,context.temp_allocator); row(ctx,45); ui.text(ctx,relative)
        procedures,types,data:=0,0,0
        for &candidate in a.catalog.entries { if candidate.package_path!=entry.package_path || !catalog_visible(a,&candidate) { continue }; #partial switch candidate.kind { case .Procedure,.Overload: procedures+=1; case .Type: types+=1; case .Constant,.Global: data+=1 } }
        row(ctx,45); ui.text(ctx,fmt.tprintf("%d procedures / %d types / %d data declarations",procedures,types,data))
        row(ctx); if button(ctx,"Browse declarations") { browse_package(a,entry) }
        if a.view_mode==.Relationships { row(ctx); if button(ctx,"Imports / importers") { focus_declaration(a,entry) } }
    } else if entry.signature!="" { row(ctx,80); ui.text(ctx,short_text(entry.signature,500)) }
    if a.view_mode==.VisualCode || a.view_mode==.Source { state_input_controls(a,entry) }
    if entry.documentation!="" { row(ctx,65); ui.text(ctx,short_text(entry.documentation,350)) }
    if entry.members!="" { row(ctx,65); ui.text(ctx,fmt.tprintf("Members: %s",short_text(entry.members,350))) }
    if a.view_mode==.Source { source_language_actions(a) }
    else if entry.foreign_role==.Binding { source_binding_actions(a,entry.source) }
    else if entry.foreign_role==.Variable { ld_variable_actions(a,entry.source,entry.name) }
    if source_file_button(a,entry.source) { return }
    if entry.restrictions!="" { row(ctx,35); ui.text(ctx,entry.restrictions) }
    if a.view_mode==.VisualCode && (entry.body!=nil || entry.kind==.Procedure && entry.file in a.catalog.pending_syntax) { row(ctx); if button(ctx,"Open procedure body") { open_declaration(a,entry); return } }
    if a.view_mode==.Relationships && entry.kind!=.Package {
        columns(ctx,2,24); if button(ctx,"Calls / callers") { open_relations(a,.Call,entry.key) }; if button(ctx,"Type relations") { open_relations(a,.Type,entry.key) }
        columns(ctx,2,24); if button(ctx,"Data uses") { open_relations(a,.Data,entry.key) }; if button(ctx,"All neighbors") { a.relationship_filters=nil; open_overview(a,entry.key) }
    }
    if entry.kind==.Import && !a.explore_only { row(ctx); if button(ctx,"Load referenced package") { path:=e.import_destination(&a.project.config,entry.package_path,entry.signature); if path!="" { append(&a.project.config.loaded_packages,strings.clone(path)); a.dirty=true; refresh_index(a); return } } }
    if a.view_mode==.Relationships {
        row(ctx,22); ui.heading(ctx,"Related declarations")
        neighbors:=cached_catalog_neighbors(a,entry)
        shown,incoming,outgoing:=neighbors.shown,neighbors.incoming,neighbors.outgoing
        // Act after drawing every row: focusing may rebuild the cache the rows live in.
        clicked:=-1
        for neighbor in neighbors.rows {
            row(ctx,24); ui_id(ctx,neighbor.id)
            if button(ctx,neighbor.label) { clicked=neighbor.other }
            ui.pop_id(ctx)
        }
        row(ctx,22); ui.label(ctx,fmt.tprintf("%d outgoing / %d incoming",outgoing,incoming))
        if clicked>=0 { focus_declaration(a,&a.catalog.entries[clicked]) }
        if shown==0 { row(ctx,45); ui.text(ctx,"No visible neighbors. Include dependencies or inactive declarations to expand the view.") }
        else if shown>16 { row(ctx,45); ui.text(ctx,"Open All neighbors to explore the remaining relationships.") }
    }
    annotation:=e.annotation(&a.project,entry.key)
    if a.inspect_id!=e.Id(0xffffffffffffffff) || a.edit_annotation_key!=entry.key {
        text_set(&a.edit_notes,annotation.notes); text_set(&a.edit_tags,annotation.tags)
        a.edit_annotation_key=strings.clone(entry.key); a.inspect_id=e.Id(0xffffffffffffffff)
    }
    row(ctx); if .CHANGE in ui.checkbox(ctx,"Favorite",&annotation.favorite) { a.dirty=true }
    if field(ctx,"Tags",&a.edit_tags) { edit_annotation_text(a,&annotation.tags,&a.edit_tags) }
    if field(ctx,"Notes",&a.edit_notes) { edit_annotation_text(a,&annotation.notes,&a.edit_notes) }
    row(ctx)
    if button(ctx,"Save annotation") { a.status=save_editor(a,include_workspace=false); if a.status=="" { a.status="Annotation saved to the local workspace" } }
}
variable_inspector :: proc(a:^Editor,g:^e.Graph,n:^e.Node) {
    ctx:=&a.ui
    field(ctx,"Variable name",&a.edit_name); field(ctx,"Type",&a.edit_type)
    if n.kind==.Assign { field(ctx,"Assignment operator",&a.edit_op) }
    row(ctx); if button(ctx,"Apply variable properties") {
        checkpoint(a); error:=e.record_variable_name(g,n.id,text_get(&a.edit_name)); n.type_name=own_text(&a.edit_type)
        if n.kind==.Assign { n.operation=own_text(&a.edit_op); if e.store_assignment_operator(n)=="" { error="Unsupported assignment operator" } }
        for &socket in n.inputs { if socket.kind==.Value { socket.type_name=n.type_name } }
        if n.kind==.Read { e.sync_read_output(g,n) }
        else { for &socket in n.outputs { if socket.kind==.Value { socket.type_name=n.type_name } } }
        for &link in g.links { if link.from_node!=n.id && link.to_node!=n.id { continue }
            from:=e.socket_by_id(e.node_by_id(g,link.from_node),link.from_socket,true); to:=e.socket_by_id(e.node_by_id(g,link.to_node),link.to_socket,false)
            link.broken=from==nil || to==nil; if !link.broken { link.broken=!e.compatible(from.type_name,to.type_name) }
        }
        a.node_name_edit={}; a.status="Variable properties updated"; if error!="" { a.status=error }
    }
    if n.kind==.Read {
        row(ctx,24); address:=n.read_address; error:=e.read_address_error(g,n)
        if !n.read_address && error!="" {
            r:=ui.layout_next(ctx); box:=ui.Rect{r.x,r.y,r.h,r.h}
            ui.draw_rect(ctx,box,ctx.style.colors[.BASE]); ui.draw_box(ctx,box,ctx.style.colors[.BORDER])
            ui.draw_text(ctx,ctx.style.font,"Address (&)",{r.x+r.h+3,r.y+(r.h-ctx.text_height(ctx.style.font))/2},{110,121,139,255})
        } else if .CHANGE in ui.checkbox(ctx,"Address (&)",&address) { variable_address_changed(a,g,n,address) }
        if error!="" { row(ctx,44); ui.text(ctx,error) }
    }
    if n.kind==.Read || n.kind==.Assign { row(ctx); if button(ctx,"Choose stored variable...") { a.popup=.Variables } }
    row(ctx,44)
    if n.kind==.Read { ui.text(ctx,"Read outputs the value, or the variable's address when Address (&) is checked. Choose a stored variable or enter its name.") }
    else if n.kind==.Assign { ui.text(ctx,"Writes its input to an existing variable when execution reaches this Store. Immediate call-result Stores can appear as attached rows on the Call.") }
    else { ui.text(ctx,"Initializes a local variable when execution reaches this Store. Connect an expression or enter an inline value; immediate call-result Stores can attach to the Call.") }
    for socket in n.inputs { if socket.kind==.Value {
        row(ctx,20); ui.label(ctx,fmt.tprintf("in %s: %s",socket.name,socket.type_name))
        if socket.has_default { row(ctx,24); ui_id(ctx,socket.id); clicked:=button(ctx,fmt.tprintf("Require wire for %s",socket.name)); ui.pop_id(ctx); if clicked { checkpoint(a); e.clear_input_default(g,n.id,socket.id); a.node_input_edit={} } }
    } }
    for socket in n.outputs { if socket.kind==.Value { row(ctx,20); ui.label(ctx,fmt.tprintf("out %s: %s",socket.name,socket.type_name)) } }
    row(ctx); if button(ctx,"Collapse / expand") { checkpoint(a); n.collapsed=!n.collapsed }
}
inspector :: proc(a:^Editor,w,h:f32) {
    if a.view_mode==.Source { source_side_panel_ui(a,w,h); return }
    ctx:=&a.ui; if !panel(ctx,"Inspector",inspector_panel_rect(a,w,h),true) { return }; defer ui.end_window(ctx)
    memory_path_controls(a)
    tracking_graph_inspector(a)
    inspector_contents(a,w,h)
}
inspector_contents :: proc(a:^Editor,w,h:f32) {
    ctx:=&a.ui
    row(ctx,30); ui.heading(ctx,"Inspector"); g:=current_graph(a); n:^e.Node; if g!=nil { n=e.node_by_id(g,a.selected) }
    if site,caller:=selected_call_site(a); site!=nil {
        row(ctx); ui.heading(ctx,"Call site")
        row(ctx); ui.label(ctx,fmt.tprintf("%s → %s",caller.name,site.label))
        if site.unresolved { row(ctx); ui.label(ctx,"Unresolved target") }
        if site.conditional { row(ctx); ui.label(ctx,"Conditional call") }
        if caller.file!=nil {
            row(ctx); if button(ctx,"Open in Source tab") {
                a.tabs.request={kind=.Definition,definition={name=site.label,source=site.source}}
            }
        }
        if a.call_query.allocators { allocator_context_inspector(a) }
        return
    }
    if call_path_active(a) {
        entry:=selected_catalog_entry(a)
        if e.call_path_procedure(entry) && n!=nil && n.id!=a.view.nodes[0].id {
            row(ctx); if button(ctx,"Start path here") { start_call_query(a,entry); return }
        }
        if a.call_query.allocators { allocator_context_inspector(a); return }
    }
    if memory_available(a) {
        if a.memory_view.enabled { memory_inspector(a,g); return }
        if n!=nil { row(ctx); if button(ctx,"Follow memory") { memory_follow(a,g,n); return } }
    }
    if type_root_view(a) { type_view_inspector(a); return }
    if import_root_view(a) { import_view_inspector(a); return }
    if n!=nil && (relation_view(a) || procedure_root_view(a)) && a.catalog!=nil && n.callee!="" {
        entry:=selected_catalog_entry(a) if call_path_active(a) else e.catalog_entry(a.catalog,n.callee)
        if entry!=nil { declaration_inspector(a,entry); return }
    }
    if n!=nil {
        if n.kind==.Branch && !relation_view(a) { branch_inspector(a,g,n); return }
        if a.inspect_id!=n.id { text_set(&a.edit_name,n.name); text_set(&a.edit_value,n.value); text_set(&a.edit_type,n.type_name); text_set(&a.edit_op,n.operation); if n.kind==.Frame { text_set(&a.edit_op,fmt.tprintf("%g,%g",e.flow_node_width(g,n),max(100,n.size[1]))) }; a.inspect_id=n.id }
        row(ctx); if variable_card(n) { ui.label(ctx,variable_card_title(n)) } else if e.string_node(n) { ui.label(ctx,"String") } else { ui.label(ctx,fmt.tprintf("%v / node %d",n.kind,n.id)) }
        call_store_inspector(a,g,n)
        if g.read_only {
            row(ctx,60); ui.text(ctx,"Visual Code is read-only. Round sockets carry values; square sockets show execution order.")
            if n.kind==.Declare {
                row(ctx,18); ui.label(ctx,"Variable name"); row(ctx,26)
                ui.read_only_field(ctx,ui.layout_next(ctx),n.name)
                row(ctx,18); ui.label(ctx,"Type"); row(ctx,26)
                ui.read_only_field(ctx,ui.layout_next(ctx),n.type_name)
            }
            if n.kind==.Read {
                row(ctx,24); ui.checkbox_face(ctx,ui.layout_next(ctx),"Address (&)",n.read_address,0,false)
            }
            if n.kind==.Call && n.callee!="" { row(ctx); if button(ctx,"Open called procedure") { enter_selected(a,g,false); return } }
            if n.kind==.Entry { state_input_controls(a,state_graph_procedure(a,n)) }
            variable_usage_controls(a,n)
            if n.kind==.Defer {
                row(ctx,44); ui.text(ctx,fmt.tprintf("%s. The last action registered in this block runs first.",n.operation))
                if n.previous_defer!=0 { row(ctx); if button(ctx,"Go to previous defer in block") { focus_flow_node(a,n.previous_defer); return } }
            }
            if n.kind==.Continue {
                row(ctx); ui.text(ctx,n.operation)
                if loop:=e.node_by_id(g,n.continue_loop); loop!=nil {
                    row(ctx); if button(ctx,"Go to target loop") { focus_flow_node(a,loop.id); return }
                    if loop.loop_post!=0 { row(ctx); if button(ctx,"Go to post step") { focus_flow_node(a,loop.loop_post); return } }
                }
            }
            if n.kind==.Break {
                row(ctx); ui.text(ctx,n.operation)
                if n.break_target!=0 {
                    row(ctx); if button(ctx,"Go to exited statement") { focus_flow_node(a,n.break_target); return }
                    if next:=e.execution_next(g,n.break_target); next!=0 {
                        row(ctx); if button(ctx,"Go to following statement") { focus_flow_node(a,next); return }
                    }
                }
            }
            if n.kind==.Fallthrough && n.next_case!=0 {
                row(ctx); if button(ctx,"Go to next case body") { enter_selected(a,g,false); return }
            }
            row(ctx,22); ui.heading(ctx,"Socket types")
            for socket in n.inputs { if socket.kind==.Value { row(ctx,20); ui.label(ctx,fit_text(fmt.tprintf("in %s: %s",socket.name,socket.type_name),a.right_width-24,16)) } }
            for socket in n.outputs { if socket.kind==.Value { row(ctx,20); ui.label(ctx,fit_text(fmt.tprintf("out %s: %s",socket.name,socket.type_name),a.right_width-24,16)) } }
            if source_file_button(a,n.source) { return }
            if n.body_scope!=0 {
                if n.when_condition_scope!=0 {
                    row(ctx); if button(ctx,"Inspect compile-time condition") { enter_body_scope(a,g,n.when_condition_scope); return }
                }
                label:="Open right operand" if n.kind==.ConditionalOperand else "Enter body"
                if n.kind==.Defer { label="Open deferred action" }
                if n.kind==.OrElse { label="Open fallback" }
                if n.kind==.When { label="Open when body" }
                if n.kind==.Switch || n.kind==.TypeSwitch { label="Open case selection" }
                if n.kind==.SwitchCase { label="Open case body" }
                if n.kind==.ProcedureLiteral { label="Open procedure body" }
                if n.kind==.Ternary { label="Open true expression" }
                row(ctx); if button(ctx,label) { enter_selected(a,g,false) }
                if n.kind==.Ternary { row(ctx); if button(ctx,"Open false expression") { enter_selected(a,g,true) } }
                if n.kind==.When && n.else_scope!=0 { row(ctx); if button(ctx,"Open else body") { enter_selected(a,g,true) } }
                if n.kind==.Switch || n.kind==.TypeSwitch {
                    for arm in g.nodes { if arm.scope!=n.body_scope || arm.kind!=.SwitchCase { continue }
                        row(ctx); if button(ctx,arm.name) { enter_body_scope(a,g,arm.body_scope); return }
                    }
                }
            }
            if literal:=e.procedure_call_literal(g,n); literal!=nil && literal.body_scope!=0 {
                row(ctx); if button(ctx,"Open procedure body") { enter_body_scope(a,g,literal.body_scope); return }
            }
            row(ctx,22); preview_label:="SOURCE PREVIEW"; if e.string_node(n) { preview_label="STRING VALUE" }; ui.label(ctx,preview_label)
            if e.string_node(n) {
                row(ctx,26); ui.read_only_field(ctx,ui.layout_next(ctx),string_value_preview(n.value))
                row(ctx,45); ui.text(ctx,"This field shows the value read from the source string. Read the full statement in the Source panel below."); return
            }
            lines:=strings.split(n.value,"\n",context.temp_allocator)
            for line,i in lines { if i>=10 { break }; row(ctx,19); ui.label(ctx,fit_text(line,a.right_width-24,16)) }
            row(ctx,45); ui.text(ctx,"Read the full statement in the Source panel below."); return
        }
        if operator_card(n) { operator_inspector(a,g,n); return }
        if n.kind==.Declare || e.is_store_node(n) { store_statement_inspector(a,g,n); return }
        if variable_card(n) { variable_inspector(a,g,n); return }
        if e.text_literal_node(n) { string_inspector(a,g,n); return }
        field(ctx,"Name / variable",&a.edit_name); field(ctx,"Value / field name",&a.edit_value); field(ctx,"Type",&a.edit_type); op_label:="Comparison operator"; if n.kind==.Frame { op_label="Frame width,height" }; field(ctx,op_label,&a.edit_op)
        if n.kind==.Read { row(ctx); if button(ctx,"Choose stored variable...") { a.popup=.Variables } }
        row(ctx); if button(ctx,"Apply node properties") {
            checkpoint(a); n.name=own_text(&a.edit_name); n.value=own_text(&a.edit_value); n.type_name=own_text(&a.edit_type); n.operation=own_text(&a.edit_op)
            if n.kind==.Frame { parts:=strings.split(n.operation,",",context.temp_allocator); if len(parts)==2 { width,wok:=strconv.parse_f32(strings.trim_space(parts[0])); height,hok:=strconv.parse_f32(strings.trim_space(parts[1])); if wok && hok { n.size={max(e.FLOW_NODE_WIDTH,width)/e.NODE_WIDTH_SCALE,max(100,height)} } } }
            for &s in n.inputs { if s.kind==.Value && n.kind!=.Branch && n.kind!=.While && n.kind!=.Cast && n.kind!=.Field && n.kind!=.Call && n.kind!=.Return && n.kind!=.Construct { s.type_name=n.type_name } }
            for &s in n.outputs { if s.kind==.Value && n.kind!=.Entry && n.kind!=.Call { s.type_name=n.type_name; if n.kind==.Compare { s.type_name="bool" } } }
            for &l in g.links { from,to:=e.node_by_id(g,l.from_node),e.node_by_id(g,l.to_node); so,si:=e.socket_by_id(from,l.from_socket,true),e.socket_by_id(to,l.to_socket,false); if so!=nil && si!=nil { l.broken=!e.compatible(so.type_name,si.type_name) } }
        }
        if n.kind==.Construct { field(ctx,"Fields: name:type, name:type",&a.params); row(ctx); if button(ctx,"Set constructor fields") { fields,err:=e.parse_parameters(&a.project,text_get(&a.params)); if err=="" { checkpoint(a); e.sync_sockets(&a.project,&n.inputs,fields[:]) }; a.status=err } }
        row(ctx); if button(ctx,"Collapse / expand") { checkpoint(a); n.collapsed=!n.collapsed }
        if n.body_scope!=0 { columns(ctx,2,24); if button(ctx,"Enter body") { enter_selected(a,g,false) }; if button(ctx,"Enter else") { enter_selected(a,g,true) } }
        if n.kind==.Call { row(ctx,48); ui.text(ctx,fmt.tprintf("Call: %s\nImport: %s",n.callee,n.import_path)) }
        row(ctx,28); ui.heading(ctx,"Socket types")
        for s in n.inputs {
            row(ctx,18); ui.label(ctx,fmt.tprintf("in %s: %s",s.name,s.type_name))
            if s.kind==.Value && s.has_default { row(ctx,24); ui_id(ctx,s.id); clicked:=button(ctx,fmt.tprintf("Require wire for %s",s.name)); ui.pop_id(ctx); if clicked { checkpoint(a); e.clear_input_default(g,n.id,s.id); a.node_input_edit={} } }
        }; for s in n.outputs { row(ctx,18); ui.label(ctx,fmt.tprintf("out %s: %s",s.name,s.type_name)) }; return
    }
    if a.catalog!=nil && a.entry_key!="" {
        entry:=selected_catalog_entry(a); if entry!=nil {
            declaration_inspector(a,entry); return
        }
    }
    if g==nil {
        row(ctx,80)
        if a.view_mode==.Relationships { ui.text(ctx,"Choose a declaration in the catalog to see its relationships.") }
        else { ui.text(ctx,"Choose a procedure, type, or import in the catalog to see its Visual Code.") }
        return
    }
    if g.read_only {
        row(ctx,140)
        if a.view_mode==.Relationships { ui.text(ctx,"Select a node to inspect its declaration and relationships. Use the mode buttons above the canvas to switch views.\n\nMMB pan / wheel zoom\nHome fits the graph / . fits selection") }
        else { ui.text(ctx,"Double-click a procedure to open its body in Visual Code. Back returns to the caller or procedure root.\n\nMMB pan / wheel zoom\nHome fits the graph / . fits selection\nBackspace returns to parent") }
        return
    }
    if a.inspect_id!=g.id { text_set(&a.edit_name,g.name); text_set(&a.params,parameters_text(g.params[:])); text_set(&a.results,parameters_text(g.results[:])); text_set(&a.package_dir,g.package_dir); text_set(&a.package_name,g.package_name); a.inspect_id=g.id }
    field(ctx,"Procedure name",&a.edit_name); field(ctx,"Inputs: name:type",&a.params); field(ctx,"Results: name:type",&a.results); field(ctx,"Destination directory",&a.package_dir); field(ctx,"Package name",&a.package_name)
    if g.source_file!="" { row(ctx,18); ui.label(ctx,"Destination file"); row(ctx,24); ui.label(ctx,g.source_file) }
    row(ctx); if button(ctx,"Apply signature") {
        params,pe:=e.parse_parameters(&a.project,text_get(&a.params)); results,re:=e.parse_parameters(&a.project,text_get(&a.results))
        if pe!="" || re!="" { a.status=e.cat(pe,re) } else { checkpoint(a); g.name=own_text(&a.edit_name); g.params=params; g.results=results; g.package_dir=own_text(&a.package_dir); g.package_name=own_text(&a.package_name); e.sync_signature(&a.project,g.id); a.status="Signature updated; broken links are highlighted" }
    }
    row(ctx); if button(ctx,"Add nodes (Shift+A)") { a.popup=.Add; a.add_position={0,0}; a.replace_id=0 }
    row(ctx); if button(ctx,"Edit struct / enum types") { a.popup=.Types; a.type_id=0; text_set(&a.edit_name,"NewType"); text_set(&a.params,""); text_set(&a.edit_value,"Idle,Active") }
    row(ctx,100); ui.text(ctx,"MMB pan | Wheel zoom\nHome frame all | . frame selected\nG move | Shift+D duplicate\nTab parent | Enter body | Shift+Enter else\nAlt+RMB lazy connect\nCtrl+RMB cut links")
}
bottom_panel :: proc(a:^Editor,w,h:f32) {
    area:=gfx.Rectangle{a.left_width,h-a.bottom_height-24+ui.SPLITTER_WIDTH,w-a.left_width-a.right_width,max(0,a.bottom_height-ui.SPLITTER_WIDTH)}
    ctx:=&a.ui; if !panel(ctx,"Source and diagnostics",area) { return }; defer ui.end_window(ctx)
    labels:=[]string{"Odin source","Validation and compiler messages","Process output"}
    if a.source_tab<0 || a.source_tab>DOCUMENTATION_TAB { a.source_tab=0 }
    memory:=memory_mode_active(a)
    // The temporary Memory tab leaves the saved source pane intact.
    memory_tab :: DOCUMENTATION_TAB+1
    tabs:=[]string{"Source","Diagnostics","Output","Documentation","Memory lifetimes"}
    if !memory { tabs=tabs[:memory_tab] }
    active:=memory_tab if memory && a.memory_view.lifetimes_selected else a.source_tab
    widths:[memory_tab+2]i32
    body:=ui.get_layout(ctx).body
    for label,index in tabs { widths[index]=min(body.w,ctx.text_width(ctx.style.font,label)+20) }
    widths[len(tabs)]= -1
    ui.layout_row(ctx,widths[:len(tabs)+1],24)
    for label,index in tabs {
        layout:=ui.get_layout(ctx)
        if layout.x+widths[index]>body.w { ui.layout_row(ctx,widths[index:len(tabs)+1],24) }
        if ui.tab_button(ctx,label,active==index) {
            active=index
            if memory { a.memory_view.lifetimes_selected=index==memory_tab }
            if index!=memory_tab { a.source_tab=index; a.source_scroll=0 }
        }
    }
    if active==DOCUMENTATION_TAB { documentation_panel(a); return }
    if active==memory_tab {
        row(ctx,-1)
        memory_timeline_panel(a,ui.layout_next(ctx))
        return
    }
    if site,_:=selected_call_site(a); a.source_tab==0 && site!=nil {
        relative,_:=e.relative_path(a.root,site.source.file,context.temp_allocator)
        ui.label(ctx,fmt.tprintf("%s:%d:%d",relative,site.source.line,site.source.column))
    } else if a.source_tab==0 && a.source_location.file!="" {
        relative,_:=e.relative_path(a.root,a.source_location.file,context.temp_allocator)
        ui.label(ctx,fmt.tprintf("%s:%d",short_text(relative,55),a.source_location.line))
    } else { ui.label(ctx,labels[a.source_tab]) }
    list_names:=[3]string{"Source preview lines","Diagnostic list","Process output lines"}
    name:=list_names[a.source_tab]
    cnt:=ui.get_container(ctx,name)
    row(ctx,-1)
    pitch:=19+ctx.style.spacing
    if a.source_scroll>=0 {
        cnt.scroll={0,i32(a.source_scroll)*pitch}
        a.source_scroll= -1
    }
    if a.source_tab==1 {
        ui.begin_panel(ctx,name); defer ui.end_panel(ctx)
        for d,i in a.diagnostics { row(ctx,24); ui_id(ctx,i); if button(ctx,short_text(d.message,90)) { select_diagnostic(a,d) }; ui.pop_id(ctx) }
        if a.process_job!=nil && e.job_done(a.process_job) { for d,i in a.process_job.diagnostics { row(ctx,24); ui_id(ctx,i+1000); if button(ctx,short_text(d.message,90)) { select_diagnostic(a,d) }; ui.pop_id(ctx) } }
        if a.catalog!=nil { for d,i in a.catalog.diagnostics { row(ctx,24); ui_id(ctx,i+2000); if button(ctx,short_text(d.message,90)) { select_diagnostic(a,d) }; ui.pop_id(ctx) } }; return
    }
    text:="Select a declaration or graph node to inspect its source."
    base_line:=0
    if a.source_tab==2 {
        if a.process_job!=nil { sync.mutex_lock(&a.process_job.mutex); text=strings.clone(strings.to_string(a.process_job.output),context.temp_allocator); if a.process_job.finished { text=fmt.tprintf("%s\nExit status: %d",text,a.process_job.exit_code) }; sync.mutex_unlock(&a.process_job.mutex) } else { text="No process has been started." }
    } else {
        content:=selected_source_content(a)
        if content.available { text=content.text; base_line=content.first_line-1 }
    }
    lines:=a.source_view_lines
    if a.view_mode!=.Source || a.source_tab!=0 || !a.source_view_content.available {
        lines=strings.split(text,"\n",context.temp_allocator)
    }
    extent:=ui.Vec2{0,max(0,i32(len(lines))*pitch-ctx.style.spacing)}
    cnt.content_size=extent
    ui.begin_panel(ctx,name); defer { ui.end_panel(ctx); cnt.content_size=extent }
    // Keep the preview's three-line wheel step and render only visible lines.
    if ctx.scroll_target==cnt { ctx.wheel.y=i32(-gfx.mouse_wheel()*3*f32(pitch)) }
    layout:=ui.get_layout(ctx).body
    first:=max(0,int((cnt.scroll.y-ctx.style.padding)/pitch))
    last:=min(len(lines),first+int(cnt.body.h/pitch)+3)
    previous_font:=ctx.style.font
    if a.source_tab==0 { ctx.style.font=ui.Font(SOURCE_VIEW_FONT_TAG) }
    defer ctx.style.font=previous_font
    for i in first..<last {
        role:=ui.Role.TEXT
        if a.source_tab==0 && a.source_location.file!="" && base_line+i+1==a.source_location.line { role=.ACCENT }
        rect:=ui.Rect{layout.x,layout.y+i32(i)*pitch,layout.w,19}
        line:=lines[i]
        if a.source_tab==0 {
            line=ui.expand_display_tabs(strings.trim_suffix(line,"\r"))
        }
        ui.draw_control_text(ctx,fmt.tprintf("%4d  %s",base_line+i+1,short_text(line,160)),rect,role)
    }
}
popup_title :: proc(popup:Popup) -> string {
    switch popup {
    case .None: return "Action dialog"
    case .Add: return "Add nodes and procedures"
    case .Helpers: return "Graph helpers"
    case .NewGraph: return "New procedure"
    case .Types: return "Struct and enum types"
    case .Settings: return "Settings"
    case .Choose: return "Choose a connection"
    case .ProjectFolder: return "Open project"
    case .MissingProject: return "Folder not found"
    case .Variables: return "Variables in this scope"
    case .OperatorOperation: return "Choose operation"
    case .OperatorType: return "Choose input type"
    case .MainMenu: return "Application menu"
    case .KeyboardHelp: return "Keyboard shortcuts"
    case .PathTarget: return "Find call path"
    case .MemoryScope: return "Memory scope"
    case .ExplorerMenu: return "Explorer actions"
    case .EditorTabMenu: return "Editor tab actions"
    case .NodeMenu: return "Node actions"
    case .DocumentationMenu: return "Documentation actions"
    case .MemoryFilterChoice: return "Memory filter options"
    case .ExplorerCreate: return "Create in Explorer"
    }
    return "Action dialog"
}
popup_rect :: proc(w,h:f32,popup:Popup) -> ui.Rect {
    max_width,max_height,vertical_margin:f32=560,700,100
    if popup==.MemoryScope { max_width,max_height,vertical_margin=960,960,64 }
    if popup==.MissingProject { max_height=206 }
    width:=min(max_width,max(1,w-40)); height:=min(max_height,max(1,h-vertical_margin))
    return {i32(max(0,(w-width)/2)),i32(max(0,(h-height)/2)),i32(width),i32(height)}
}
close_popup :: proc(a:^Editor) {
    if a.popup==.MemoryScope { memory_scope_cancel(&a.cleanup_review) }
    if a.popup==.MainMenu { ui.get_container(&a.ui,"Recent locations").open=false }
    #partial switch a.popup {
    case .ExplorerMenu,.EditorTabMenu,.NodeMenu,.DocumentationMenu,.MemoryFilterChoice,.MainMenu,.MemoryScope:
        ui.get_container(&a.ui,popup_title(a.popup)).open=false
    }
    focus:=ui.Id(0)
    if a.popup==.MemoryFilterChoice && a.cleanup_review.filter_menu.seen==a.ui.frame {
        focus=a.cleanup_review.filter_menu.anchor_id
        a.ui.focus_seen=focus!=0
    }
    a.popup=.None; a.pending_node=0; a.pending_socket=0; a.pending_output=false; a.replace_id=0
    ui.set_focus(&a.ui,focus)
}
popup_ui :: proc(a:^Editor,w,h:f32) {
    if a.popup==.MainMenu { main_menu_popup(a,w,h); return }
    if a.popup==.ExplorerMenu { explorer_context_menu_ui(a,w,h); return }
    if a.popup==.EditorTabMenu { editor_tab_menu_ui(a,i32(w),i32(h)); return }
    if a.popup==.DocumentationMenu { documentation_menu_ui(a,i32(w),i32(h)); return }
    if a.popup==.NodeMenu {
        source:=a.node_menu_source
        if pointer_action_menu(a,&a.node_menu,i32(w),i32(h),NODE_OPEN_SOURCE_LABEL,source.file!="") {
            request_source_file_tab(a,source)
        }
        return
    }
    if a.popup==.MemoryFilterChoice { memory_filter_choice_menu(a,i32(w),i32(h)); return }
    if a.popup==.None { return }; ctx:=&a.ui; title:=popup_title(a.popup); rect:=popup_rect(w,h,a.popup)
    ui.push_clip_rect(ctx,{0,0,i32(w),i32(h)})
    ui.draw_rect(ctx,{0,0,i32(w),i32(h)},{7,12,16,104})
    ui.draw_rect(ctx,{rect.x+4,rect.y+5,rect.w,rect.h},{4,9,12,100})
    ui.draw_box(ctx,{rect.x-1,rect.y-1,rect.w+2,rect.h+2},ctx.style.colors[.SPLITTER_LINE])
    ui.pop_clip_rect(ctx)
    // The title bar stays outside the scrolling body, keeping its X visible.
    cnt:=ui.get_container(ctx,title); cnt.rect=rect; cnt.open=true
    options:=ui.Options{.NO_RESIZE,.NO_SCROLL} if a.popup==.MemoryScope else ui.Options{.NO_RESIZE}
    if !ui.begin_window(ctx,title,rect,options) { return }; defer ui.end_window(ctx)
    if !cnt.open { close_popup(a); return }
    #partial switch a.popup {
    case .KeyboardHelp: keyboard_help_ui(ctx)
    case .PathTarget: call_path_target_picker(a)
    case .MemoryScope: memory_scope_picker_ui(a)
    case .Add:
        field(ctx,"Search nodes and procedures",&a.query); g:=current_graph(a); if g==nil || g.read_only { row(ctx,80); ui.text(ctx,"Open an authored procedure to add nodes."); return }
        families:=[4]string{"Integer Math","Float Math","Boolean Logic","String Operators"}
        types:=[4]string{"i32","f64","bool","string"}
        operations:=[4]string{"add","add","and","equal"}
        for label,index in families {
            if !e.fuzzy_match(text_get(&a.query),label) { continue }
            row(ctx,26); if button(ctx,label) {
                checkpoint(a); id:=e.create_node(&a.project,g,.Operator,pending_add_scope(a,g),a.add_position,types[index])
                a.status=e.configure_operator(&a.project,g,id,types[index],operations[index]); finalize_add(a,id); return
            }
        }
        if e.fuzzy_match(text_get(&a.query),"String") {
            row(ctx,26); if button(ctx,"String") {
                checkpoint(a); id:=e.create_node(&a.project,g,.Literal,pending_add_scope(a,g),a.add_position,"string")
                finalize_add(a,id); return
            }
        }
        if e.fuzzy_match(text_get(&a.query),"Character rune") {
            row(ctx,26); if button(ctx,"Character") {
                checkpoint(a); id:=e.create_node(&a.project,g,.Literal,pending_add_scope(a,g),a.add_position,"rune")
                finalize_add(a,id); return
            }
        }
        if e.fuzzy_match(text_get(&a.query),"String Length len") {
            row(ctx,26); if button(ctx,"String Length (len)") {
                checkpoint(a); id:=e.create_node(&a.project,g,.Operator,pending_add_scope(a,g),a.add_position,"string")
                a.status=e.configure_operator(&a.project,g,id,"string","length"); finalize_add(a,id); return
            }
        }
        kinds:=[16]e.Node_Kind{.Literal,.Cast,.Declare,.Variable,.Read,.Assign,.Branch,.While,.Range,.Return,.Construct,.Field,.Reroute,.Frame,.Call,.Source}
        for kind in kinds {
            label:=fmt.tprintf("%v",kind); if kind==.Variable { label="Store" }; if kind==.Assign { label="Store (assign existing)" }
            if kind==.Call || kind==.Source || !e.fuzzy_match(text_get(&a.query),label) && !e.fuzzy_match(text_get(&a.query),fmt.tprintf("%v",kind)) { continue }; if a.replace_id!=0 && (kind==.Branch || kind==.While || kind==.Range) { continue }
            row(ctx,22); if button(ctx,label) { checkpoint(a); id:=e.create_node(&a.project,g,kind,pending_add_scope(a,g),a.add_position); finalize_add(a,id); return }
        }
        for &target in a.project.graphs { if !e.fuzzy_match(text_get(&a.query),target.name) { continue }; row(ctx,24); ui_id(ctx,target.id); clicked:=button(ctx,fmt.tprintf("Procedure: %s",target.name)); ui.pop_id(ctx); if clicked {
            checkpoint(a); path,alias:="",""; if target.package_dir!=g.package_dir { path,_=relative_import(e.join_path(a.root,g.package_dir),e.join_path(a.root,target.package_dir)); alias=target.package_name }
            params:=e.procedure_parameters(&a.project,&target,g,target.params[:]); results:=e.procedure_parameters(&a.project,&target,g,target.results[:])
            id:=e.create_call(&a.project,g,pending_add_scope(a,g),a.add_position,target.id,target.name,params[:],results[:],path,alias); finalize_add(a,id); return
        } }
        scope:=pending_add_scope(a,g)
        for parent in g.nodes { if parent.scope==scope || !e.within_scope(g,scope,parent.scope) { continue }; for output in parent.outputs { if output.kind!=.Value { continue }
            label:=fmt.tprintf("Capture: %s / %s",parent.name,output.name); if !e.fuzzy_match(text_get(&a.query),label) { continue }; row(ctx,22); ui_id(ctx,output.id); clicked:=button(ctx,label); ui.pop_id(ctx)
            if clicked { checkpoint(a); id:=e.create_node(&a.project,g,.Reroute,scope,a.add_position,output.type_name); n:=e.node_by_id(g,id); n.name=strings.clone(label); a.status=e.connect(&a.project,g,parent.id,output.id,id,n.inputs[0].id); finalize_add(a,id); return }
        } }
        shown:=0; if a.catalog!=nil { for entry in a.catalog.entries { if !entry.callable || !e.fuzzy_match(text_get(&a.query),entry.name) { continue }; shown+=1; if shown>8 { row(ctx); ui.label(ctx,"Refine search for more matches"); break }; row(ctx,22); ui_id(ctx,entry.key); clicked:=button(ctx,fmt.tprintf("%s.%s",entry.package_name,entry.name)); ui.pop_id(ctx); if clicked { add_catalog_call(a,entry.key,a.add_position); return } } }
    case .NewGraph:
        field(ctx,"Name",&a.edit_name); field(ctx,"Inputs: name:type, name:type",&a.params); field(ctx,"Results: name:type, name:type",&a.results); field(ctx,"Destination directory",&a.package_dir); field(ctx,"Package",&a.package_name)
        row(ctx); if button(ctx,"Create procedure") {
            params,pe:=e.parse_parameters(&a.project,text_get(&a.params)); results,re:=e.parse_parameters(&a.project,text_get(&a.results))
            if !e.valid_identifier(text_get(&a.edit_name)) || !e.valid_identifier(text_get(&a.package_name)) || pe!="" || re!="" { a.status="Invalid signature; use name:type fields"; return }
            checkpoint(a); id:=e.create_graph(&a.project,own_text(&a.edit_name),own_text(&a.package_dir),own_text(&a.package_name)); g:=e.graph_by_id(&a.project,id); g.params=params; g.results=results; e.sync_signature(&a.project,id); open_graph(a,id); a.popup=.None; frame_graph(a,false)
        }
    case .Settings:
        preload:=!a.memory_preload_disabled
        row(ctx); if .CHANGE in ui.checkbox(ctx,"Load Memory overview when a project opens",&preload) { set_memory_preload(a,preload) }
        memory_investigation_setting(a)
        row(ctx,18); ui.label(ctx,"Source directory"); row(ctx,40); ui.text(ctx,a.root)
        if a.explore_only {
            row(ctx,18); ui.label(ctx,"Odviser metadata folder")
            context.allocator=context.temp_allocator
            row(ctx,65); ui.text(ctx,e.metadata_dir(a.root))
            message:=persistence_notice(a)
            if message=="" { message="Save records your layout, notes, and source catalog in this folder." }
            row(ctx,50); ui.text(ctx,message)
        }
        if !a.explore_only { field(ctx,"Compiler executable",&a.compiler) }
        field(ctx,"Odin root (core/vendor imports)",&a.odin_root)
        if !a.explore_only { columns(ctx,2,18); ui.label(ctx,"Entry package"); ui.label(ctx,"Working directory"); columns(ctx,2,24); _=ui.textbox(ctx,a.entry_package.bytes[:],&a.entry_package.length); _=ui.textbox(ctx,a.working_dir.bytes[:],&a.working_dir.length); field(ctx,"Target (blank = host)",&a.target) }
        field(ctx,"Library folders separated by ;",&a.roots); field(ctx,"Collections: name=path;name=path",&a.collections); field(ctx,"Defines: NAME=value;NAME=value",&a.defines)
        if !a.explore_only { field(ctx,"Run arguments separated by ;",&a.arguments) }
        row(ctx); if button(ctx,"Apply settings") {
            checkpoint(a); c:=&a.project.config; c.compiler=own_text(&a.compiler); c.odin_root=own_text(&a.odin_root); c.entry_package=own_text(&a.entry_package); c.working_directory=own_text(&a.working_dir); c.target=own_text(&a.target); c.library_roots=split_setting(text_get(&a.roots)); c.defines=split_setting(text_get(&a.defines)); c.run_arguments=split_setting(text_get(&a.arguments)); clear(&c.collections)
            for item in split_setting(text_get(&a.collections)) { parts:=strings.split(item,"=",context.temp_allocator); if len(parts)==2 { append(&c.collections,e.Collection{strings.clone(parts[0]),strings.clone(parts[1])}) } }; a.popup=.None; refresh_index(a)
        }
    case .Types:
        for t in a.project.types { row(ctx); ui_id(ctx,t.id); clicked:=button(ctx,t.name); ui.pop_id(ctx); if clicked { a.type_id=t.id; text_set(&a.edit_name,t.name); text_set(&a.params,parameters_text(t.fields[:])); text_set(&a.edit_value,strings.join(t.values[:],",",context.temp_allocator)); a.type_is_enum=t.kind==.Enum } }
        field(ctx,"Type name",&a.edit_name); row(ctx); _=ui.checkbox(ctx,"Enum (otherwise struct)",&a.type_is_enum)
        if a.type_is_enum { field(ctx,"Members separated by commas",&a.edit_value) } else { field(ctx,"Fields: name:type, name:type",&a.params) }
        row(ctx); if button(ctx,"Save type") {
            if !e.valid_identifier(text_get(&a.edit_name)) { a.status="Invalid type name"; return }; fields,err:=e.parse_parameters(&a.project,text_get(&a.params)); if !a.type_is_enum && err!="" { a.status=err; return }
            checkpoint(a); t:^e.Type_Declaration; for &existing in a.project.types { if existing.id==a.type_id { t=&existing } }
            if t==nil { append(&a.project.types,e.Type_Declaration{id=e.new_id(&a.project)}); t=&a.project.types[len(a.project.types)-1] }
            t.name=own_text(&a.edit_name); g:=current_graph(a); t.package_dir="."; t.package_name="main"; if g!=nil { t.package_dir=g.package_dir; t.package_name=g.package_name }; t.kind=.Struct; clear(&t.values); clear(&t.fields)
            if a.type_is_enum { t.kind=.Enum; for value in strings.split(text_get(&a.edit_value),",",context.temp_allocator) { append(&t.values,strings.clone(strings.trim_space(value))) } } else { t.fields=fields }; a.popup=.None
        }
    case .Choose:
        g:=current_graph(a); if g==nil { return }; for choice,i in a.choices { n,m:=e.node_by_id(g,choice.a),e.node_by_id(g,choice.b); so,si:=e.socket_by_id(n,choice.ao,true),e.socket_by_id(m,choice.bi,false); if so==nil || si==nil { continue }; row(ctx); ui_id(ctx,i); clicked:=button(ctx,fmt.tprintf("%s.%s -> %s.%s (%s)",n.name,so.name,m.name,si.name,so.type_name)); ui.pop_id(ctx); if clicked { checkpoint(a); a.status=e.connect(&a.project,g,choice.a,choice.ao,choice.b,choice.bi); a.popup=.None; break } }
    case .Helpers:
        g:=current_graph(a)
        if g!=nil && g.read_only {
            row(ctx); if button(ctx,"Frame all (Home)") { frame_graph(a,false); a.popup=.None }
            row(ctx); if button(ctx,"Frame selected (.)") { frame_graph(a,true); a.popup=.None }
            row(ctx,140)
            if a.view_mode==.Relationships { ui.text(ctx,"Select a node to inspect its relationships. Double-click or Enter focuses its dependencies. Choose Visual Code above the canvas to explore the selected declaration.\n\nMiddle mouse pans / wheel zooms\nSave keeps your arrangement") }
            else { ui.text(ctx,"Double-click a procedure to open its body. Tab returns to the parent.\n\nMiddle mouse pans / wheel zooms\nG moves selected nodes\nBackspace returns to parent\nSave keeps your arrangement") }
            return
        }
        row(ctx); if button(ctx,"Add node / procedure (Shift+A)") { a.popup=.Add; a.add_position={0,0}; text_set(&a.query,"") }
        row(ctx); if button(ctx,"Frame all (Home)") { frame_graph(a,false); a.popup=.None }
        row(ctx); if button(ctx,"Frame selected (Numpad .)") { frame_graph(a,true); a.popup=.None }
        row(ctx); if button(ctx,"Replace selected (Shift+S)") { a.replace_id=a.selected; a.popup=.Add; text_set(&a.query,"") }
        row(ctx,180); ui.text(ctx,"Alt+RMB drag connects compatible sockets.\nShift+Alt+RMB offers socket choices.\nCtrl+RMB drag cuts links.\nDrag a socket into empty space to add a node.\nExecution links stay inside their body scope.\nUse frames and reroutes to organize graphs.")
    case .ProjectFolder:
        project_folder_ui(a)
    case .MissingProject:
        missing_project_ui(a)
    case .Variables:
        variable_browser_ui(a)
    case .OperatorOperation,.OperatorType:
        operator_menu_ui(a)
    case .ExplorerCreate:
        explorer_create_ui(a)
    }
}
inspector_panel_rect :: proc(a:^Editor,w,h:f32) -> gfx.Rectangle {
    return {w-a.right_width+ui.SPLITTER_WIDTH,44,max(0,a.right_width-ui.SPLITTER_WIDTH),h-68}
}

Panel_Divider :: enum { None, Explorer, Inspector, Bottom }

BOTTOM_PANEL_MIN :: 120
BOTTOM_PANEL_TOP_RESERVE :: 300 // the bottom panel leaves this much of the window above it

panel_dividers :: proc(a:^Editor,w,h:f32) -> [Panel_Divider]ui.Splitter {
    left,right,bottom:=i32(a.left_width),i32(w-a.right_width),i32(h-bottom_panel_height(a,h)-24)
    size :: ui.SPLITTER_WIDTH
    height:=max(0,i32(h)-68)
    if state_page(a)!=nil { return {.None={},.Explorer={{left-size,44,size,height},true},.Inspector={},.Bottom={}} }
    return {
        .None={},
        .Explorer={{left-size,44,size,height},true},
        .Inspector={{right,44,size,height},true},
        .Bottom={{left,bottom,max(0,right-left),size},false},
    }
}

panel_splitter_at :: proc(a:^Editor,mouse:gfx.Vector2,w,h:f32) -> Panel_Divider {
    if a.popup==.None {
        for divider,id in panel_dividers(a,w,h) {
            if id!=.None && ui.contains(divider.rect,{i32(mouse.x),i32(mouse.y)}) { return id }
        }
    }
    return .None
}

draw_panel_dividers :: proc(a:^Editor,w,h:f32) {
    hovered:=panel_splitter_at(a,gfx.mouse_position(),w,h)
    for divider,id in panel_dividers(a,w,h) {
        if id!=.None { ui.draw_splitter(&a.ui,divider,a.splitter==.None && id==hovered,id==a.splitter) }
    }
}

update_resize_cursor :: proc(a:^Editor,w,h:f32) {
    divider:=a.splitter
    if divider==.None { divider=panel_splitter_at(a,gfx.mouse_position(),w,h) }
    cursor:=gfx.MouseCursor.DEFAULT
    if a.ui.text_hovered { cursor=.TEXT }
    if a.popup==.None {
        if a.source_links.hovered || a.catalog_reveal_hovered { cursor=.POINTER }
        if a.reset_timeline_resize_cursor { cursor=.RESIZE_EW }
        switch divider { case .Explorer,.Inspector: cursor=.RESIZE_EW; case .Bottom: cursor=.RESIZE_NS; case .None: }
    }
    if a.splitter==.None && (a.ui.scrollbar.hovered || a.ui.scrollbar.dragging) { cursor=.POINTER }
    if cursor!=a.mouse_cursor { gfx.set_cursor(cursor); a.mouse_cursor=cursor }
}

splitters :: proc(a:^Editor,w,h:f32) {
    if a.popup!=.None { a.splitter=.None; return }
    if gfx.mouse_pressed(.LEFT) {
        press:=gfx.press_position(.LEFT)
        if ui.scrollbar_at(&a.ui,{i32(press.x),i32(press.y)}) { return }
        a.splitter=panel_splitter_at(a,press,w,h)
        // Double-clicking the Memory overview's divider restores its default split.
        if a.splitter==.Bottom && cleanup_tab_active(a) && gfx.mouse_click_count(.LEFT)==2 {
            a.persistence.workspace_dirty=true
            a.memory_details_share[a.cleanup_review.page]=0; a.splitter=.None; return
        }
        switch a.splitter {
        case .Explorer: a.splitter_offset=a.left_width-press.x
        case .Inspector: a.splitter_offset=a.right_width-(w-press.x)
        case .Bottom: a.splitter_offset=bottom_panel_height(a,h)-(h-24-press.y)
        case .None:
        }
    }
    if a.splitter==.None { return }
    mouse:=gfx.release_position(.LEFT) if gfx.mouse_released(.LEFT) else gfx.mouse_position()
    a.persistence.workspace_dirty=true
    switch a.splitter {
    case .Explorer: a.left_width=clamp(mouse.x+a.splitter_offset,220,max(220,w-a.right_width-GRAPH_SIDEBAR_MIN_CANVAS))
    case .Inspector: a.right_width=clamp(w-mouse.x+a.splitter_offset,250,max(250,w-a.left_width-GRAPH_SIDEBAR_MIN_CANVAS))
    case .Bottom:
        height:=clamp(h-24-mouse.y+a.splitter_offset,BOTTOM_PANEL_MIN,max(BOTTOM_PANEL_MIN,h-BOTTOM_PANEL_TOP_RESERVE))
        // The Memory overview keeps a share, so the split survives a window resize.
        if cleanup_tab_active(a) { a.memory_details_share[a.cleanup_review.page]=height/memory_tab_height(h) } else { a.bottom_height=height }
    case .None:
    }
    if gfx.mouse_released(.LEFT) { a.splitter=.None }
}
// State Explorer keeps keyboard focus while browsing rows and filters.
// Text inputs, including Find, still own their editing shortcuts.
editor_shortcuts_available :: proc(a:^Editor) -> bool {
    if a.popup!=.None { return false }
    return a.ui.focus_id==0 || state_page(a)!=nil && a.ui.editor.id==0 && !a.source_find.focus
}

ui_frame :: proc(a:^Editor) {
    profile_begin(a)
    if gfx.input_cancelled() {
        ui.set_focus(&a.ui,0); a.ui.active=0; a.ui.mouse_down_bits={}; a.ui.key_down_bits={}
        a.splitter=.None; cancel_canvas_gesture(a)
    }
    if gfx.mouse_pressed(.LEFT) && gfx.mouse_click_count(.LEFT)!=2 {
        a.click_node=0; a.catalog_click_key=""
    }
    popup_at_start:=a.popup!=.None
    w,h:=f32(gfx.window_width()),f32(gfx.window_height()); splitters(a,w,h)
    graph_sidebar_update_layout(a,w,h)
    graph_sidebar_input(a)
    if a.pinned_imports.id!=0 && gfx.mouse_pressed(.LEFT) {
        press:=gfx.press_position(.LEFT)
        if popup_at_start || !gfx.contains(press,a.canvas) || graph_sidebar_blocks_canvas(a,press) { a.pinned_imports={} }
    }
    if !a.framed { frame_graph(a,false); a.framed=true }
    service_index_job(a)
    service_memory_preload(a)
    a.state_explorer.input_tip=false
    service_state(a)
    service_memory_scope(a)
    service_pending_catalog_save(a)
    service_source_scan(a,gfx.focused())
    if a.process_job!=nil && !a.process_reported && e.job_done(a.process_job) { a.process_reported=true; set_status(a,"Process finished with exit status %d",a.process_job.exit_code); if len(a.process_job.diagnostics)>0 { a.source_tab=1 } }
    ctrl:=gfx.key_down(.LCTRL)||gfx.key_down(.RCTRL)
    if ctrl && editor_shortcuts_available(a) && gfx.key_pressed(.O) { main_menu_run(a,.Open) }
    if ctrl && editor_shortcuts_available(a) {
        if gfx.key_pressed(.S) { main_menu_run(a,.Save) }
        if gfx.key_pressed(.Z) || gfx.key_pressed(.Y) { menu_history_step(a,gfx.key_pressed(.Y) || gfx.key_down(.LSHIFT) || gfx.key_down(.RSHIFT)) }
    }
    if gfx.key_pressed(.F5) && editor_shortcuts_available(a) { start_compiler(a,.Build,true) }
    if gfx.key_pressed(.ESCAPE) && a.popup!=.None && a.ui.autoscroll.target==nil && !(a.popup==.MainMenu && a.main_menu.recent_open) { close_popup(a) }
    input_controls(&a.ui)
    a.reset_timeline_resize_cursor=false
    modal:^ui.Container
    if a.popup!=.None { modal=ui.get_container(&a.ui,popup_title(a.popup)) }
    // A click in the Explorer leaves the pointer over the tree. Let plain Tab
    // return immediately, while focused controls keep their keyboard navigation.
    cycle_tabs:=gfx.key_pressed(.TAB) && gfx.key_press_modifiers(.TAB).ctrl
    state_active:=state_page(a)!=nil
    parent_tab:=!cycle_tabs && !state_active && gfx.key_pressed(.TAB) && a.view_mode==.VisualCode && !popup_at_start && modal==nil &&
        a.ui.focus_id==0 && !ctrl && .SHIFT not_in a.ui.key_down_bits && .ALT not_in a.ui.key_down_bits &&
        (len(a.navigation)>0 || a.viewing && a.body_entry_key!="")
    if parent_tab { cancel_canvas_gesture(a); go_parent(a) }
    tab:=gfx.key_pressed(.TAB) && !cycle_tabs && !parent_tab && a.popup!=.ExplorerMenu && a.popup!=.MainMenu &&
        (state_active || modal!=nil || a.ui.focus_id!=0 || !gfx.contains(gfx.mouse_position(),a.canvas))
    allow_autoscroll:=gfx.focused() && !gfx.input_cancelled() && a.splitter==.None && a.open_project_at==""
    ui.begin(&a.ui,modal,tab,gfx.seconds(),allow_autoscroll)
    explorer_context_menu_capture_input(a)
    profile_mark(a,.Prepare)
    if !popup_at_start && a.popup==.None && a.splitter==.None { update_canvas_motion(a) } else { a.canvas_middle_drag=false }
    toolbar(a,w)
    saved_width:=a.graph_workspace.width
    if state_page(a)!=nil { a.graph_workspace.width=max(1,w-a.graph_workspace.x) }
    editor_tabs_ui(a)
    a.graph_workspace.width=saved_width
    if !cleanup_tab_active(a) && state_page(a)==nil { graph_header(a); node_controls_ui(a) }
    profile_mark(a,.Header)
    catalog_panel(a,h); profile_mark(a,.Explorer)
    if p:=state_page(a); p!=nil {
        state_explorer_ui(a,p,w,h)
    } else if cleanup_tab_active(a) {
        cleanup_review_ui(a,w,h)
    } else {
        if source_memory_active(a) { source_memory_prepare(a) }
        else if memory_available(a) && a.memory_view.enabled { memory_prepare(a,current_graph(a)) }
        branch_sidebar_ui(a); store_sidebar_ui(a); inspector(a,w,h); profile_mark(a,.Inspector)
        bottom_panel(a,w,h); source_view_ui(a,!popup_at_start)
    }
    draw_panel_dividers(a,w,h); popup_ui(a,w,h); profile_mark(a,.Source)
    if a.state_explorer.input_tip && a.popup==.None {
        panel_tooltip(&a.ui,i32(w),i32(h)-24,{"Only writes through this input are tracked.",
            "Other arguments or globals may refer to the same data.",
            "Inferred read-only has no compiler enforcement."})
    }
    if !popup_at_start && a.popup==.None && a.splitter==.None { graph_sidebar_canvas_input(a) }
    if gfx.mouse_released(.LEFT) { a.pending_click_node=0 }
    ui.end(&a.ui)
    update_resize_cursor(a,w,h)
    profile_mark(a,.Input)
    gfx.begin_frame(); gfx.clear_background({16,23,29,255}); if a.view_mode!=.Source { draw_canvas(a); draw_graph_sidebar(a) }; profile_mark(a,.Canvas)
    render_controls(a.ui.commands[:]); gfx.clear_clip()
    status:=a.status
    if a.popup==.MainMenu && a.main_menu.recent_open {
        i:=a.main_menu.recent_selected
        if i>=0 && i<len(a.recent_projects) { status=a.recent_projects[i].root }
    }
    if a.ui.autoscroll.target!=nil { status="Move farther from the marker to scroll faster. Click or press Esc to stop." }
    if notice:=persistence_notice(a); notice!="" { status=fmt.tprintf("%s  |  %s",notice,status) }
    colors:=&a.ui.style.colors
    gfx.rect_i(0,i32(h-24),i32(w),24,transmute(gfx.Color)colors[.CHROME])
    gfx.rect_i(0,i32(h-24),i32(w),1,transmute(gfx.Color)colors[.BORDER])
    draw_text(short_text(status,175),12,h-20,14,transmute(gfx.Color)colors[.SECONDARY_TEXT])
    if a.dirty || a.persistence.workspace_dirty { draw_text("unsaved",w-75,h-20,14,transmute(gfx.Color)colors[.ACCENT]) }
    profile_mark(a,.Render)
    gfx.end_frame(); profile_mark(a,.Present)
}
