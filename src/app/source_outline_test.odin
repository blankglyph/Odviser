package main

import "core:mem"
import "core:strings"
import "core:testing"
import e "../engine"
import ui "../ui"

@test
source_outline_uses_original_order_and_member_locations :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    source:="package outline\r\nimport tools \"core:fmt\"\r\nPair :: struct {\r\n    left, right: i32,\r\n}\r\nChoice :: enum {\r\n    First,\r\n    Last = 7,\r\n}\r\nEither :: union {\r\n    i32,\r\n    string,\r\n}\r\nlimit :: 4\r\ncount: i32\r\nworker :: proc() { local := 3; _ = local }\r\nwhen true { conditional :: 5 }\r\n"
    symbols,err:=source_outline_symbols(source_content_for_location("build/outline-test.odin",source,{},true),mem.dynamic_arena_allocator(&arena))
    testing.expect(t,err=="",err)
    previous:= -1
    for symbol in symbols {
        if symbol.parent<0 { testing.expect(t,symbol.source.offset>=previous); previous=symbol.source.offset }
        testing.expect(t,symbol.source.line==source_line_at_offset(source,symbol.source.offset),"Every jump retains original CRLF file coordinates")
    }
    pair:=source_outline_find(symbols[:],"Pair"); right:=source_outline_find(symbols[:],"right")
    choice:=source_outline_find(symbols[:],"Choice"); last:=source_outline_find(symbols[:],"Last")
    variant:=source_outline_find(symbols[:],"string")
    testing.expect(t,pair>=0 && right>=0 && choice>=0 && last>=0 && variant>=0)
    if pair<0 || right<0 || choice<0 || last<0 || variant<0 { return }
    testing.expect(t,symbols[pair].kind=="Struct" && symbols[pair].child_count==2 && symbols[right].parent==pair && symbols[right].detail=="i32")
    testing.expect(t,symbols[choice].kind=="Enum" && symbols[last].parent==choice && symbols[last].source.line==8)
    testing.expect(t,symbols[variant].kind=="Variant" && symbols[variant].source.line==12)
    testing.expect(t,symbols[0].kind=="Import" && symbols[0].name=="tools" && symbols[0].catalog_kind==.Import)
    testing.expect(t,symbols[pair].catalog_kind==.Type && symbols[right].catalog_kind==.Global)
    testing.expect(t,symbols[last].catalog_kind==.Constant && symbols[variant].catalog_kind==.Type)
    testing.expect(t,source_outline_find(symbols[:],"worker")>=0 && source_outline_find(symbols[:],"conditional")>=0)
    testing.expect(t,source_outline_find(symbols[:],"local")== -1,"Procedure locals do not crowd the file outline")
    outline:=Source_Outline{symbols=symbols}
    count:=len(source_outline_visible(&outline))
    testing.expect_value(t,count,len(symbols)-6)
    outline.symbols[pair].collapsed=false
    testing.expect_value(t,len(source_outline_visible(&outline)),count+2)
}

@test
source_outline_navigation_retains_the_file_and_caches_independent_source :: proc(t:^testing.T) {
    a:=new(Editor); defer free(a)
    mem.dynamic_arena_init(&a.session_arena); defer mem.dynamic_arena_destroy(&a.session_arena)
    defer destroy_source_outline(&a.source_outline)
    previous:=context.allocator; context.allocator=mem.dynamic_arena_allocator(&a.session_arena); defer { context.allocator=previous }
    a.view_mode=.Source
    source:=e.cat("package outline\nRecord :: struct { value: i32 }\n",strings.repeat("// spacer\n",80),"target :: proc() {}\n")
    content:=source_content_for_location("build/displayed.odin",source,{},true)
    set_source_view_content(a,content)
    selection:=View_Selection{kind=.Container,path=content.file,container_kind=.File}; a.source_view_selection=selection
    index:=source_outline_find(a.source_outline.symbols[:],"target")
    testing.expect(t,index>=0); if index<0 { return }
    source_outline_jump(a,index)
    testing.expect(t,a.source_view_content.text==source && a.source_view_selection==selection && a.entry_key=="", "Outline jumps preserve the whole file and Explorer selection")
    testing.expect(t,a.source_view_target_line==83 && a.source_view_start_line==79 && a.source_view_reset_scroll)
    a.source_outline.symbols[0].collapsed=false; before:=raw_data(a.source_outline.symbols)
    set_source_view_content(a,content)
    testing.expect(t,raw_data(a.source_outline.symbols)==before && !a.source_outline.symbols[0].collapsed &&
                     a.source_view_target_line==83 && a.source_outline.selected==index+1,"An unchanged file keeps its outline, expanded groups and highlighted target")
    changed:=source_content_for_location("build/other.odin","package other\nother_symbol :: 8\n",{},true)
    set_source_view_content(a,changed)
    testing.expect(t,len(a.source_outline.symbols)==1 && a.source_outline.symbols[0].name=="other_symbol" && a.source_outline.selected==0 && a.source_view_target_line==0,"Changing files clears old symbols and jump state")
}

@test
source_outline_bulk_buttons_toggle_groups_in_the_displayed_file :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=new(Editor)
    defer destroy_source_outline(&a.source_outline)
    defer release_source_state(a)
    ui.init(&a.ui,nil,nil); defer ui.destroy(&a.ui)
    a.ui.text_width=proc(_:ui.Font,s:string)->i32 { return i32(len(s))*7 }
    a.ui.text_height=proc(_:ui.Font)->i32 { return 16 }
    a.view_mode=.Source; a.right_width=285

    source:="package outline\nRecord :: struct { value: i32 }\nChoice :: enum { First, Last }\ntarget :: proc() {}\n"
    content:=source_content_for_location("build/displayed.odin",source,{},true)
    set_source_view_content(a,content)
    draw :: proc(a:^Editor) { source_side_panel_ui(a,1100,700) }
    outline:=&a.source_outline
    testing.expect_value(t,len(source_outline_visible(outline)),3)
    if !testing.expect(t,memory_overview_click_text(a,draw,"Expand all",true)) { return }
    testing.expect_value(t,len(source_outline_visible(outline)),6)
    ui.begin(&a.ui); draw(a); ui.end(&a.ui)
    body:=source_outline_container(a).body
    guide_x:=body.x+a.ui.style.padding+CATALOG_TREE_DISCLOSURE_WIDTH/2
    guides:=0
    for item in a.ui.commands {
        if rect,ok:=item.variant.(ui.Command_Rect); ok && item.clip==body && rect.rect.x==guide_x &&
           rect.rect.w==1 && rect.rect.h==SOURCE_OUTLINE_ROW_HEIGHT && rect.color==a.ui.style.colors[.BORDER] {
            guides+=1
        }
    }
    testing.expect_value(t,guides,3)
    source_outline_jump(a,1)
    if !testing.expect(t,memory_overview_click_text(a,draw,"Collapse all",true)) { return }
    testing.expect_value(t,len(source_outline_visible(outline)),3)
    testing.expect_value(t,a.source_view_target_line,2)
    if !testing.expect(t,memory_overview_click_text(a,draw,"Expand all",true)) { return }
    set_source_view_content(a,source_content_for_location("build/other.odin","package outline\nother :: 1\n",{},true))
    set_source_view_content(a,content)
    testing.expect_value(t,len(source_outline_visible(outline)),3)
}

@test
source_outline_distinguishes_file_content_from_declaration_fragments :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    source:="package outline\nworker :: proc() {}\n"
    offset:=strings.index(source,"worker")
    fragment:=source_content_for_location("build/outline-fragment.odin",source,e.Source_Location{offset=offset,end_offset=len(source)-1})
    symbols,err:=source_outline_symbols(fragment,mem.dynamic_arena_allocator(&arena))
    testing.expect(t,!fragment.whole_file && len(symbols)==0 && err=="","Declaration fragments do not impersonate complete files")
    empty:=source_content_for_location("build/outline-empty.odin","package empty\n",{},true)
    symbols,err=source_outline_symbols(empty,mem.dynamic_arena_allocator(&arena))
    testing.expect(t,empty.whole_file && len(symbols)==0 && err=="")
    invalid:=source_content_for_location("build/outline-invalid.odin","package broken\nvalue :: struct {",{},true)
    _,err=source_outline_symbols(invalid,mem.dynamic_arena_allocator(&arena))
    testing.expect(t,err!="","Malformed files expose a parse warning instead of silently claiming a complete outline")
}
