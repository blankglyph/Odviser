package main

import "core:fmt"
import "core:os"
import "core:strings"
import e "../engine"
import gfx "../desktop"
import ui "../ui"

Source_View_Smoke :: struct {
    main,helper,record:^e.Catalog_Entry,
    source,file_key,other_file_key,body_key:string,
    outline_scroll:ui.Vec2,
    collapsed_tree_height:i32,
    recent_project,recent_source:string,
    autoscroll_origin:gfx.Vector2,
    paused_scroll:ui.Vec2,
    call_site_scroll,definition_scroll:ui.Vec2,
    shown_source,menu_source:e.Source_Location,
    menu_origin:gfx.Vector2,
    graph_tab,graph_tab_count:int,
    find_tab:int,
    selected,scope:e.Id,
    authored:e.Id,
    position,pan:e.Vec2,
    zoom:f32,
    done:bool,
}
source_view_smoke_state:Source_View_Smoke

source_link_smoke_hover :: proc(a:^Editor,label:string,in_code:bool) {
    for command in a.ui.commands {
        text,ok:=command.variant.(ui.Command_Text)
        if !ok || text.str!=label || (uintptr(text.font)==SOURCE_VIEW_FONT_TAG)!=in_code { continue }
        point:=text.pos+ui.Vec2{4,5}
        if ui.contains(command.clip,point) { smoke_mouse(gfx.Vector2(point)); return }
    }
    smoke_expect(false,fmt.tprintf("Visible Source control or token %s",label))
}

source_find_smoke_hover :: proc(a:^Editor,icon:ui.Icon) {
    bar:=ui.get_container(&a.ui,"Source find").body
    for command in a.ui.commands {
        if symbol,ok:=command.variant.(ui.Command_Icon); ok && symbol.id==icon {
            point:=ui.Vec2{symbol.rect.x+symbol.rect.w/2,symbol.rect.y+symbol.rect.h/2}
            if ui.contains(bar,point) && ui.contains(command.clip,point) { smoke_mouse(gfx.Vector2(point)); return }
        }
    }
    smoke_expect(false,fmt.tprintf("Find control %v is visible",icon))
}

source_find_smoke_highlighted :: proc(a:^Editor) -> bool {
    for command in a.ui.commands {
        if label,ok:=command.variant.(ui.Command_Text); ok && label.str=="Find" {
            return label.color==a.ui.style.colors[.ON_ACCENT]
        }
    }
    return false
}

source_link_smoke_text :: proc(a:^Editor,label:string) -> bool {
    for command in a.ui.commands {
        if text,ok:=command.variant.(ui.Command_Text); ok && text.str==label { return true }
    }
    return false
}

source_view_smoke_gutter :: proc(a:^Editor,line:int) {
 found:bool
    label:=fmt.tprintf("%d",line)
    for command in a.ui.commands {
        text,ok:=command.variant.(ui.Command_Text)
        if !ok || strings.trim_space(text.str)!=label { continue }
        if f32(text.pos[0])>=a.canvas.x && f32(text.pos[0])<a.canvas.x+100 && f32(text.pos[1])>=a.canvas.y && f32(text.pos[1])<a.canvas.y+a.canvas.height { found=true; break }
    }
    smoke_expect(found,"Source gutter renders the original file line rather than a rebased fragment number")
}

source_view_smoke_content :: proc(a:^Editor,entry:^e.Catalog_Entry,first,last:int) {
    expected:=source_content_for_entry(entry); actual:=a.source_view_content
    smoke_expect(a.view_mode==.Source && actual.available && actual.file==entry.source.file,"Source view displays the selected declaration's original file")
    smoke_expect(actual.text==expected.text && actual.first_line==first && actual.last_line==last,"Source declaration contains only its exact text and original one-based line range")
    smoke_expect(!strings.contains(actual.text,"package source_fixture"),"Declaration selection excludes unrelated file text")
    smoke_expect(selected_catalog_entry(a)==entry,"Source selection retains exact catalog identity")
    source_view_smoke_gutter(a,first)
}

source_view_smoke_whole_file :: proc(a:^Editor,s:^Source_View_Smoke) {
    actual:=a.source_view_content
    smoke_expect(a.view_mode==.Source && actual.available && actual.file==s.main.source.file && actual.text==s.source && actual.first_line==1,fmt.tprintf("File label displays main.odin at line one (frame %d, showing %s at line %d)",a.ui.frame,actual.title,actual.first_line))
    smoke_expect(selected_catalog_entry(a)==nil && a.entry_key=="","Selecting a file does not impersonate its first procedure")
}

source_view_smoke_highlight :: proc(a:^Editor,fragment:string,kind:Source_Highlight_Kind) {
 found:bool
    for command in a.ui.commands {
        text,ok:=command.variant.(ui.Command_Text)
        if !ok || uintptr(rawptr(text.font))!=SOURCE_VIEW_FONT_TAG { continue }
        if strings.contains(text.str,fragment) && text.color==source_highlight_color(kind) { found=true; break }
    }
    smoke_expect(found,fmt.tprintf("Native Source renders %q as %v",fragment,kind))
}

source_view_smoke_input :: proc(a:^Editor,frame:int) {
    s:=&source_view_smoke_state; if s.done { return }
    if frame>0 { smoke_mouse(smoke_pointer) }
    if frame>=502 && frame<557 { editor_tab_smoke_input(a,frame-502); return }
    frame:=frame if frame<557 else frame-55
    switch frame {
    case 0:
        // Keep the syntax fixtures' original code viewport below the tab strip.
        gfx.set_window_size(gfx.window_width(),gfx.window_height()+EDITOR_TAB_BAR_HEIGHT)
        // This opt-in smoke owns a fresh project under Odviser/build.
        // Original blank lines make rebased declaration gutters fail visibly.
        s.source="package source_fixture\n\n// Record keeps its original line numbers.\nRecord :: struct {\n\tvalue:\ti32,\r\n}\n\nhelper :: proc(value: i32) -> i32 {\n    doubled := value * 2\n    return doubled\n}\n\nmain :: proc() {\n\tvalue := helper(7)\r\n    _ = value\n}\n"
        s.source=fmt.aprintf("%s%s",s.source,"\nhighlight_text :: \"hello // still a string\"\nhighlight_enabled :: true\nhighlight_raw :: `first line\nsecond if /* string text */\nlast`\n/* outer comment\n   /* nested */ return \"comment text\"\n*/\n")
        for i in 0..<100 { s.source=fmt.aprintf("%sscroll_symbol_%d :: %d\n",s.source,i,i) }
        s.source=fmt.aprintf("%s// %s\n",s.source,strings.repeat("long source line ",100))
        smoke_expect(os.write_entire_file(e.join_path(a.root,"main.odin"),s.source)==nil,"Source-view fixture stays in its local smoke project")
        smoke_expect(os.write_entire_file(e.join_path(a.root,"other.odin"),"package source_fixture\nother_symbol :: 9\n")==nil,"Other Outline file stays inside the smoke project")
        defs:=e.join_path(a.root,"defs")
        smoke_expect(os.make_directory_all(defs)==nil,"Create a local definition package")
        padding:=strings.repeat("// history fixture\r\n",36)
        wide:=fmt.tprintf("// %s\r\n",strings.repeat("long source line ",80))
        provider:=e.cat("package defs\nItem :: struct { value: i32 }\n// Read the sample value.\nlookup :: proc(item: Item) -> i32 { return item.value }\n",padding,wide)
        smoke_expect(os.write_entire_file(e.join_path(defs,"provider.odin"),provider)==nil,"Write original definitions")
        smoke_expect(os.write_entire_file(e.join_path(defs,"capture_linux.odin"),"#+build linux\npackage defs\nLinux_Capture_Backend :: struct {}\nlinux_capture_init :: proc(state: ^Linux_Capture_Backend) {}\n")==nil,"Write a Linux-only definition")
        calls:=e.cat("package source_fixture\r\nimport lib \"defs\"\r\nlook_here :: proc(input: lib.Item) -> i32 {\r\n\titem := input\r\n",padding,"\tresult := lib.lookup(item = item)\r\n\t{ lib := input; result += lib.value }\r\n\t// lib.lookup is a comment\r\n",padding,wide,"\treturn result\r\n}\r\n")
        calls=e.cat(calls,"browse_capture :: proc() {\n\twhen ODIN_OS == .Linux {\n\t\tstate: lib.Linux_Capture_Backend\n\t\tlib.linux_capture_init(&state)\n\t}\n}\n")
        smoke_expect(os.write_entire_file(e.join_path(a.root,"links.odin"),calls)==nil,"Write a scrollable CRLF and tab-indented call site")
        e.destroy_job(a.index_job); a.index_job=nil
        config:=a.project.config; config.target="windows_amd64"
        a.catalog=new(e.Catalog); a.catalog^=e.build_catalog(a.root,&config)
        source_content_smoke_checks(); source_content_catalog_smoke_checks(a)
        for &entry in a.catalog.entries {
            switch entry.name { case "main": s.main=&entry; case "helper": s.helper=&entry; case "Record": s.record=&entry }
        }
        smoke_expect(s.main!=nil && s.helper!=nil && s.record!=nil,"Source fixture indexes the main/helper procedures and Record type")
        a.explore_only=true; a.include_dependencies=false; a.popup=.None
        text_set(&a.query,""); text_set(&a.filter_package,""); text_set(&a.filter_tag,"")
        a.hidden_catalog_kinds={}; a.favorite_only=false
        matches:=catalog_matches(a); rows:=build_catalog_tree(a,matches[:],a.catalog_expanded.states,true)
        for row in rows {
            if row.kind==.Directory || row.kind==.File { set_catalog_tree_expansion(&a.catalog_expanded,row.key,true) }
            if row.kind==.File && row.source_file==s.main.source.file { s.file_key=strings.clone(row.key) }
            if row.kind==.File && same_path(row.source_file,e.join_path(a.root,"other.odin")) { s.other_file_key=strings.clone(row.key) }
        }
        smoke_expect(s.file_key!="","Source fixture is selectable as an explorer file")
    case 1:
        select_catalog_declaration(a,s.main); switch_view_mode(a,.VisualCode); open_body(a,s.main)
        graph_sidebar_set_open(a,true)
        g:=current_graph(a)
        for &node in g.nodes { if node.kind==.Call && node.callee==s.helper.key { s.selected=node.id; focus_flow_node(a,node.id); break } }
        smoke_expect(s.selected!=0,"Main's procedure graph contains the helper call")
        node:=e.node_by_id(g,s.selected); node.position+=e.Vec2{23,17}; g.pan+=e.Vec2{19,-11}; g.zoom=.81
        s.position=node.position; s.pan=g.pan; s.zoom=g.zoom; s.scope=current_scope(a,g); s.body_key=strings.clone(a.view_key)
    case 3,4,51,52: smoke_hover_view_radio(a,.Source)
    case 9,10,57,58: view_preference_smoke_hover_row(a,s.file_key,false)
    case 15,16,21,22: view_preference_smoke_hover_row(a,s.file_key,true)
    case 27,28: view_preference_smoke_hover_entry(a,s.helper)
    case 33,34: view_preference_smoke_hover_entry(a,s.record)
    case 39,40: view_preference_smoke_hover_entry(a,s.main)
    case 45,46: smoke_hover_view_radio(a,.VisualCode)
    case 11,29,35,41,59: smoke_open_explorer_row()
    case 5,17,23,47,53: smoke_button(.LEFT,true)
    case 6,12,18,24,30,36,42,48,54,60: smoke_button(.LEFT,false)
    case 63:
        smoke_mouse({a.canvas.x+a.canvas.width/2,a.canvas.y+a.canvas.height/2})
    case 64:
        smoke_mouse({a.canvas.x+a.canvas.width/2,a.canvas.y+a.canvas.height/2})
        gfx.scroll_event(-3)
    case 66,67:
        cnt:=ui.get_container(&a.ui,"Source view")
        smoke_mouse({f32(cnt.body.x+6),f32(cnt.body.y+cnt.body.h+a.ui.style.scrollbar_size-1)})
    case 68: smoke_button(.LEFT,true)
    case 69:
        cnt:=ui.get_container(&a.ui,"Source view")
        smoke_mouse({f32(cnt.body.x+cnt.body.w-12),f32(cnt.body.y+cnt.body.h+a.ui.style.scrollbar_size-1)})
    case 70: smoke_button(.LEFT,false)
    case 74:
        // Seed an unrelated cached Relationships selection. Native radio
        // switches below must follow the newer Source declaration instead.
        select_catalog_declaration(a,s.record); switch_view_mode(a,.Relationships); focus_declaration(a,s.record)
    case 76,77,100,101,124,125: smoke_hover_view_radio(a,.Source)
    case 82,83: view_preference_smoke_hover_entry(a,s.helper)
    case 88,89,118,119: smoke_hover_view_radio(a,.VisualCode)
    case 94,95,112,113,136,137: smoke_hover_view_radio(a,.Relationships)
    case 106,107: view_preference_smoke_hover_entry(a,s.main)
    case 130,131: view_preference_smoke_hover_entry(a,s.record)
    case 84,108,132: smoke_open_explorer_row()
    case 78,90,96,102,114,120,126,138: smoke_button(.LEFT,true)
    case 79,85,91,97,103,109,115,121,127,133,139: smoke_button(.LEFT,false)
    case 144:
        // Also retain a specific caller node through all three projections
        // when no different declaration has been selected in between.
        select_catalog_declaration(a,s.main); switch_view_mode(a,.VisualCode); open_body(a,s.main)
        g:=current_graph(a)
        for &node in g.nodes { if node.kind==.Call && node.callee==s.helper.key { s.selected=node.id; focus_flow_node(a,node.id); break } }
        node:=e.node_by_id(g,s.selected); g.pan+=e.Vec2{29,-13}; g.zoom=.74
        s.position=node.position; s.pan=g.pan; s.zoom=g.zoom; s.scope=current_scope(a,g); s.body_key=strings.clone(a.view_key)
    case 146,147,158,159: smoke_hover_view_radio(a,.Source)
    case 152,153: smoke_hover_view_radio(a,.Relationships)
    case 164,165: smoke_hover_view_radio(a,.VisualCode)
    case 148,154,160,166: smoke_button(.LEFT,true)
    case 149,155,161,167: smoke_button(.LEFT,false)
    case 174:
        // Editable projects use a different Explorer selection path from
        // read-only exploration. Selecting another source procedure must
        // replace the current body even while the view mode stays the same.
        a.explore_only=false
    case 176,177,182,183,198,199,228,229: view_preference_smoke_hover_entry(a,s.helper)
    case 190,191,206,207,240,241: view_preference_smoke_hover_entry(a,s.main)
    case 178,192,200,208,242: smoke_open_explorer_row()
    case 230: smoke_button(.LEFT,true)
    case 184,212: smoke_button(.LEFT,true,2)
    case 179,185,193,201,209,213,234,243: smoke_button(.LEFT,false)
    case 214: smoke_key(.TAB,true)
    case 215: smoke_key(.TAB,false)
    case 218,221:
        g:=current_graph(a)
        id:=a.selected
        if frame==221 { id=s.selected }
        focus_flow_node(a,id)
        r:=node_rect(a,g,e.node_by_id(g,id))
        smoke_mouse({r.x+12,r.y+8}); smoke_button(.LEFT,true)
    case 219,222: smoke_button(.LEFT,false)
    case 220,223: smoke_button(.LEFT,true,2); smoke_button(.LEFT,false)
    case 224:
        // A catalog drag must still add a call to the original authored graph;
        // opening the same row explicitly activates that procedure.
        s.authored=e.create_graph(&a.project,"authored",".","source_fixture")
        open_graph(a,s.authored); frame_graph(a,false)
    case 232,233:
        smoke_mouse({a.canvas.x+a.canvas.width/2,a.canvas.y+a.canvas.height/2})
    case 250: switch_view_mode(a,.Source)
    case 252,253,332,333: view_preference_smoke_hover_row(a,s.file_key,false)
    case 254,327,334: smoke_open_explorer_row()
    case 263,271,279,290,298,305,313,320: smoke_button(.LEFT,true)
    case 255,264,272,280,291,299,306,314,321,328,335: smoke_button(.LEFT,false)
    case 261,262: source_outline_smoke_hover_symbol(a,"scroll_symbol_99")
    case 269,270: source_outline_smoke_hover_tab(a,"Inspector")
    case 277,278: source_outline_smoke_hover_tab(a,"Outline")
    case 282,283: source_outline_smoke_hover_symbol(a,"Record")
    case 284:
        cnt:=source_outline_container(a); smoke_mouse({f32(cnt.body.x+cnt.body.w/2),f32(cnt.body.y+cnt.body.h/2)})
        gfx.scroll_event(-4)
    case 288,289: source_link_smoke_hover(a,"Expand all",false)
    case 296,297: source_link_smoke_hover(a,"Collapse all",false)
    case 300:
        source_outline_smoke_hover_symbol(a,"Record",true)
        smoke_button(.LEFT,true)
    case 301: smoke_button(.LEFT,false)
    case 303,304: source_outline_smoke_hover_symbol(a,"value")
    case 311,312: smoke_hover_view_radio(a,.Relationships)
    case 318,319: smoke_hover_view_radio(a,.Source)
    case 325,326: source_outline_smoke_hover_file(a,s.other_file_key)
    case 338:
        body:=ui.get_container(&a.ui,"Source view").body
        s.autoscroll_origin={f32(body.x+body.w/2),f32(body.y+body.h/2)}
        smoke_mouse(s.autoscroll_origin); smoke_button(.MIDDLE,true)
    case 339,365,369,375,382: smoke_button(.MIDDLE,false)
    case 340: smoke_mouse(s.autoscroll_origin+gfx.Vector2{2,3})
    case 342: smoke_mouse(s.autoscroll_origin+gfx.Vector2{130,90})
    case 349:
        s.paused_scroll=ui.get_container(&a.ui,"Source view").scroll
        smoke_mouse(s.autoscroll_origin)
    case 354: smoke_mouse(s.autoscroll_origin-gfx.Vector2{230,150})
    case 364,368: smoke_mouse(s.autoscroll_origin); smoke_button(.MIDDLE,true)
    case 370: smoke_key(.ESCAPE,true)
    case 371: smoke_key(.ESCAPE,false)
    case 374:
        body:=source_outline_container(a).body
        smoke_mouse({f32(body.x+body.w/2),f32(body.y+body.h/2)}); smoke_button(.MIDDLE,true)
    case 377,378: source_outline_smoke_hover_file(a,s.other_file_key)
    case 379: smoke_open_explorer_row()
    case 380: smoke_button(.LEFT,false)
    case 381: smoke_mouse(s.autoscroll_origin); smoke_button(.MIDDLE,true)
    case 384:
        cnt:=catalog_tree_container(a); cnt.scroll={}
        s.autoscroll_origin={f32(cnt.body.x+cnt.body.w/2),f32(cnt.body.y+cnt.body.h/2)}
        smoke_mouse(s.autoscroll_origin); smoke_button(.MIDDLE,true)
    case 385,396,406: smoke_button(.MIDDLE,false)
    case 386: smoke_mouse({a.canvas.x+20,s.autoscroll_origin.y+100})
    case 395: smoke_button(.MIDDLE,true)
    case 397,398: source_outline_smoke_hover_file(a,s.file_key)
    case 399: smoke_open_explorer_row()
    case 400: smoke_button(.LEFT,false)
    case 405:
        ui.push_id(&a.ui,"Source and diagnostics")
        cnt:=ui.get_container(&a.ui,"Source preview lines"); ui.pop_id(&a.ui)
        s.autoscroll_origin={f32(cnt.body.x+cnt.body.w/2),f32(cnt.body.y+cnt.body.h/2)}
        smoke_mouse(s.autoscroll_origin); smoke_button(.MIDDLE,true)
    case 407: smoke_mouse(s.autoscroll_origin+gfx.Vector2{0,95})
    case 416:
        smoke_key(.ESCAPE,true) // End the bottom preview's latched autoscroll before testing link hover.
        for &entry in a.catalog.entries { if entry.name=="look_here" { select_catalog_declaration(a,&entry); break } }
    case 417:
        smoke_key(.ESCAPE,false)
        s.call_site_scroll={57,31*SOURCE_VIEW_LINE_HEIGHT+5}
        ui.get_container(&a.ui,"Source view").scroll=s.call_site_scroll
    case 418,425,426: source_link_smoke_hover(a,"lookup",true)
    case 419:
        source_link_smoke_hover(a,"Definition links",false); smoke_button(.LEFT,true)
    case 421:
        source_link_smoke_hover(a,"lookup",true); smoke_button(.LEFT,true); smoke_button(.LEFT,false)
    case 423,428,433: smoke_button(.LEFT,true)
    case 420,424,429,434: smoke_button(.LEFT,false)
    case 422,432,450: source_link_smoke_hover(a,"Definition links",false)
    case 435:
        s.definition_scroll={43,79}
        ui.get_container(&a.ui,"Source view").scroll=s.definition_scroll
    case 436,446,462: source_link_smoke_hover(a,"Back",false)
    case 441,466: source_link_smoke_hover(a,"Forward",false)
    case 454: source_link_smoke_hover(a,"value",true)
    case 458: source_link_smoke_hover(a,"item",true)
    case 437,442,447,451,455,459,463,467: smoke_button(.LEFT,true)
    case 438,443,448,452,456,460,464,468: smoke_button(.LEFT,false)
    case 471:
        for &entry in a.catalog.entries { if entry.name=="browse_capture" { select_catalog_declaration(a,&entry); break } }
    case 473,485,498: source_link_smoke_hover(a,"linux_capture_init",true)
    case 475,482,492: source_link_smoke_hover(a,"Filters",false)
    case 479,495: source_link_smoke_hover(a,"Inactive",false)
    case 489: source_link_smoke_hover(a,"Back",false)
    case 476,480,483,486,490,493,496,499: smoke_button(.LEFT,true)
    case 477,481,484,487,491,494,497,500: smoke_button(.LEFT,false)
    case 502: a.explore_only=true; smoke_key(.F10,true)
    case 503: smoke_key(.F10,false)
    case 504: smoke_key(.LEFT,true)
    case 505: smoke_key(.LEFT,false); smoke_key(.RETURN,true)
    case 506: smoke_key(.RETURN,false); smoke_key(.ESCAPE,true)
    case 507: smoke_key(.ESCAPE,false)
    case 508: smoke_key(.F10,true)
    case 509: smoke_key(.F10,false); source_link_smoke_hover(a,"Edit",false)
    case 510: source_link_smoke_hover(a,"Search name or package",false); smoke_button(.LEFT,true)
    case 511: smoke_button(.LEFT,false)
    case 512: smoke_key(.F10,true)
    case 513: smoke_key(.F10,false); smoke_key(.UP,true)
    case 514: smoke_key(.UP,false); smoke_key(.DOWN,true)
    case 515:
        smoke_key(.DOWN,false)
        tree:=catalog_tree_container(a).body
        smoke_mouse({f32(tree.x+20),f32(tree.y+20)}); smoke_button(.RIGHT,true)
    case 516: smoke_button(.RIGHT,false)
    case 517: a.explore_only=false
    case 518:
        s.recent_project=a.root
        s.recent_source=e.join_path(a.root,"defs")
        choice:=Startup_Project_Selection{s.recent_source,true}
        smoke_expect(open_project_directory(a,choice.root),"Open a local source folder explicitly as read-only")
        smoke_expect(open_project_directory(a,s.recent_project),"Return to the authored fixture")
    case 520,532: smoke_key(.F10,true)
    case 521: smoke_key(.F10,false); smoke_key(.DOWN,true)
    case 522: smoke_key(.DOWN,false); smoke_key(.RIGHT,true)
    case 523: smoke_key(.RIGHT,false); smoke_key(.ESCAPE,true)
    case 524: smoke_key(.ESCAPE,false); smoke_key(.RIGHT,true)
    case 525: smoke_key(.RIGHT,false); smoke_key(.DOWN,true)
    case 526: smoke_key(.DOWN,false); smoke_key(.RETURN,true)
    case 527: smoke_key(.RETURN,false)
    case 533: smoke_key(.F10,false); smoke_hover_popup_choice(a,"Open Recent")
    case 534:
        cnt:=ui.get_container(&a.ui,"Recent locations")
        smoke_mouse({f32(cnt.body.x+35),f32(cnt.body.y+MENU_PADDING+RECENT_ROW_HEIGHT+12)})
    case 535: smoke_button(.LEFT,true)
    case 536: smoke_button(.LEFT,false)
    case 538:
        s.find_tab=a.tabs.active
        select_catalog_container(a,.File,e.join_path(a.root,"main.odin"))
        smoke_key(.LCTRL,true); smoke_key(.F,true)
    case 539:
        smoke_key(.F,false); smoke_key(.LCTRL,false)
        smoke_text(a,"SCROLL_SYMBOL_9")
    case 540: smoke_key(.LSHIFT,true); smoke_key(.F3,true)
    case 541: smoke_key(.F3,false); smoke_key(.LSHIFT,false)
    case 542: smoke_key(.RETURN,true)
    case 543: smoke_key(.RETURN,false)
    case 544: smoke_key(.LSHIFT,true); smoke_key(.RETURN,true)
    case 545: smoke_key(.RETURN,false); smoke_key(.LSHIFT,false)
    case 546: source_find_smoke_hover(a,.ARROW_UP); smoke_button(.LEFT,true)
    case 547,549: smoke_button(.LEFT,false)
    case 548: source_find_smoke_hover(a,.CLOSE); smoke_button(.LEFT,true)
    case 550,552,554: source_link_smoke_hover(a,"Find",false); smoke_button(.LEFT,true)
    case 551,553,555:
        smoke_button(.LEFT,false)
        smoke_mouse({a.graph_workspace.x+8,a.graph_workspace.y+110})
    case 556: smoke_key(.ESCAPE,true)
    case 557: smoke_key(.ESCAPE,false); smoke_key(.F3,true)
    case 558: smoke_key(.F3,false); new_editor_tab(a)
    case 559: switch_editor_tab(a,s.find_tab)
    case 560: select_catalog_container(a,.File,e.join_path(a.root,"other.odin"))
    case 561:
        a.source_find.open=false
        a.preferred_view_mode=.VisualCode
        for &entry in a.catalog.entries {
            if entry.kind!=.Procedure || entry.name!="main" || !same_path(entry.source.file,e.join_path(a.root,"main.odin")) { continue }
            _=begin_catalog_selection(a,.VisualCode,&entry,true)
            open_procedure_root(a,&entry); s.shown_source=entry.source
            break
        }
        smoke_expect(procedure_root_view(a) && s.shown_source.line>0,"The procedure's Inspector is available before opening its file")
        s.graph_tab=a.tabs.active; s.graph_tab_count=len(a.tabs.items)
    case 562,568: source_link_smoke_hover(a,"Show source file",false); smoke_button(.LEFT,true)
    case 563,569: smoke_button(.LEFT,false)
    case 564: switch_editor_tab(a,s.graph_tab)
    case 566:
        s.graph_tab_count=len(a.tabs.items)
        open_body(a,selected_catalog_entry(a))
        g:=current_graph(a)
        for &node in g.nodes {
            if node.kind!=.Call || node.source.line==0 { continue }
            s.shown_source=node.source; s.selected=node.id; focus_flow_node(a,node.id)
            break
        }
    case 570:
        switch_editor_tab(a,s.graph_tab)
        frame_graph(a,false)
        s.graph_tab=a.tabs.active; s.graph_tab_count=len(a.tabs.items)
    case 571:
        g:=current_graph(a)
        smoke_expect(g!=nil && a.selected==s.selected,"Return to the original flow node before using the canvas menu")
        for &node in g.nodes {
            if node.id==a.selected || node.source.file=="" || !canvas_node_visible(a,g,&node) { continue }
            r:=node_rect(a,g,&node); point:=gfx.Vector2{r.x+r.width/2,r.y+min(12,r.height/2)}
            if !gfx.contains(point,a.canvas) || node_at(a,g,point)!=node.id || graph_sidebar_blocks_canvas(a,point) { continue }
            s.menu_origin=point; s.menu_source=node.source
            break
        }
        smoke_expect(s.menu_source.file!="","The visible graph has another node with source")
        smoke_mouse(s.menu_origin); smoke_button(.RIGHT,true)
    case 572,577: smoke_button(.RIGHT,false)
    case 574: smoke_mouse({10,12}); smoke_button(.LEFT,true)
    case 575,580,584: smoke_button(.LEFT,false)
    case 576: smoke_mouse(s.menu_origin); smoke_button(.RIGHT,true)
    case 579: source_link_smoke_hover(a,NODE_OPEN_SOURCE_LABEL,false); smoke_button(.LEFT,true)
    case 582: switch_editor_tab(a,s.graph_tab)
    case 583:
        source_link_smoke_hover(a,"Show source file",false)
        smoke_key(.LCTRL,true); smoke_button(.LEFT,true); smoke_key(.LCTRL,false)
    case 586: s.done=true
    }
}

source_view_smoke_verify :: proc(a:^Editor,frame:int) -> bool {
    s:=&source_view_smoke_state
    if frame>=502 && frame<557 { editor_tab_smoke_verify(a,frame-502); return false }
    frame:=frame if frame<557 else frame-55
    switch frame {
    case 8,151,163:
        actual:=a.source_view_content
        smoke_expect(a.view_mode==.Source && actual.available && actual.first_line==14 && strings.contains(actual.text,"helper(7)"),"Native Source radio displays the selected call at its original file line")
        smoke_expect(!strings.contains(actual.text,"Record ::") && !strings.contains(actual.text,"main ::"),"Selected graph element shows its own source rather than the entire enclosing file or procedure")
        source_view_smoke_gutter(a,14)
    case 14,62:
        source_view_smoke_whole_file(a,s)
        source_view_smoke_highlight(a,"package",.Keyword)
        source_view_smoke_highlight(a,"i32",.Type)
        source_view_smoke_highlight(a,"helper",.Procedure)
        source_view_smoke_highlight(a,"7",.Number)
        source_view_smoke_highlight(a,"true",.Constant)
        source_view_smoke_highlight(a,"\"hello // still a string\"",.String)
        source_view_smoke_highlight(a,"second if /* string text */",.String)
        source_view_smoke_highlight(a,"/* nested */ return \"comment text\"",.Comment)
        row,_,ok:=catalog_explorer_smoke_row(a,s.file_key)
        smoke_expect(ok && row.expanded,"Clicking a file label selects it without collapsing declarations")
        sidebar_smoke_capture(a,"source-file.png")
    case 20:
        source_view_smoke_whole_file(a,s)
        row,_,ok:=catalog_explorer_smoke_row(a,s.file_key)
        smoke_expect(ok && !row.expanded,"Only the file disclosure arrow collapses declarations")
    case 26:
        source_view_smoke_whole_file(a,s)
        row,_,ok:=catalog_explorer_smoke_row(a,s.file_key)
        smoke_expect(ok && row.expanded,"Disclosure arrow reopens declarations without changing file selection")
    case 32:
        source_view_smoke_content(a,s.helper,8,11)
        sidebar_smoke_capture(a,"source-procedure.png")
    case 38:
        source_view_smoke_content(a,s.record,4,6)
        smoke_expect(a.preferred_view_mode==.Source,"Type selection retains Source as the preferred view")
        sidebar_smoke_capture(a,"source-type.png")
    case 44:
        source_view_smoke_content(a,s.main,13,16)
        smoke_expect(strings.contains(a.source_view_content.text,"\tvalue := helper(7)\r\n"),"Source content retains the original tab and CRLF")
        preview:=fmt.tprintf("%4d  %s",14,"    value := helper(7)")
        smoke_expect(source_link_smoke_text(a,preview),"The numbered Source preview renders indentation as spaces and omits the carriage return")
    case 50:
        view_preference_smoke_expect_procedure(a,s.main,.VisualCode)
    case 56,129: source_view_smoke_content(a,s.main,13,16)
    case 65:
        smoke_expect(a.view_mode==.Source && ui.get_container(&a.ui,"Source view").scroll.y>0,"Native mouse wheel scrolls long original source text")
        sidebar_smoke_capture(a,"source-scrolled.png")
    case 67:
        smoke_expect(a.ui.scrollbar.hovered && a.mouse_cursor==.POINTER,"Hovering the Source scrollbar shows a hand even where its gutter meets the panel divider")
    case 69:
        smoke_expect(a.ui.scrollbar.dragging && a.splitter==.None,"Dragging the Source scrollbar owns the gesture at the divider")
    case 72:
        cnt:=ui.get_container(&a.ui,"Source view")
        smoke_expect(cnt.content_size.x>cnt.body.w && cnt.scroll.x>0,"Dragging the Source horizontal scrollbar reveals long lines")
        line:=max(0,int((cnt.scroll.y-a.ui.style.padding)/SOURCE_VIEW_LINE_HEIGHT))+2
        source_view_smoke_gutter(a,line)
        sidebar_smoke_capture(a,"source-horizontal.png")
    case 81,135: source_view_smoke_content(a,s.record,4,6)
    case 87,105: source_view_smoke_content(a,s.helper,8,11)
    case 93: view_preference_smoke_expect_procedure(a,s.helper,.VisualCode)
    case 99,117,141,157:
        entry:=s.helper; if frame==117 { entry=s.main }; if frame==141 { entry=s.record }
        smoke_expect(a.view_mode==.Relationships && selected_catalog_entry(a)==entry && a.relation_focus==entry.key,"Native Relationships radio follows the current selection instead of its previous cached declaration")
        node:=e.node_by_id(current_graph(a),a.selected)
        smoke_expect(node!=nil && node.callee==entry.key,"Relationship canvas and Inspector select the same current declaration")
        if frame==141 {
            smoke_expect(visual_code_view_available(a),"A selected type keeps Visual Code available in Relationships")
            smoke_expect(strings.contains(entry.signature,"\tvalue:\ti32") && strings.contains(entry.members,"value:\ti32"),
                         "The indexed type retains the source tabs")
            signature,member:=false,false
            for command in a.ui.commands {
                if text,ok:=command.variant.(ui.Command_Text); ok && f32(text.pos[0])>=a.graph_workspace.x+a.graph_workspace.width {
                    signature=signature || text.str=="    value:    i32,"
                    member=member || strings.has_prefix(text.str,"Members: value:    i32")
                }
            }
            smoke_expect(signature && member,"The Inspector expands leading and inline tabs in type signatures and member previews")
            sidebar_smoke_capture(a,"inspector-indentation.png")
        }
    case 111: source_view_smoke_content(a,s.main,13,16)
    case 123: view_preference_smoke_expect_procedure(a,s.main,.VisualCode)
    case 169:
        g:=current_graph(a); node:=e.node_by_id(g,s.selected)
        smoke_expect(a.view_mode==.VisualCode && a.view_key==s.body_key && current_scope(a,g)==s.scope && node!=nil && a.selected==s.selected && node.position==s.position && g.pan==s.pan && g.zoom==s.zoom,"An unchanged caller-node selection retains its own scope, layout and camera through Source and Relationships")
    case 181,195,203,211,245:
        entry:=s.main; if frame==181 || frame==203 { entry=s.helper }
        view_preference_smoke_expect_procedure(a,entry,.VisualCode)
        smoke_expect(a.preferred_view_mode==.VisualCode && len(a.navigation)==1 && a.navigation[0].kind==.ProcedureRoot && a.navigation[0].visual_code_root_source==entry.source,"Opening an Explorer procedure retains only its own signature card as parent")
    case 217:
        smoke_expect(procedure_root_view(a) && a.visual_code_root_key==s.main.key && len(a.navigation)==0,"Tab over the Explorer returns to the selected procedure card")
    case 219: smoke_expect(procedure_root_view(a) && len(a.navigation)==0,"Single-clicking the root card selects it")
    case 222: smoke_expect(a.body_entry_key==s.main.key && a.selected==s.selected && len(a.navigation)==1,"Single-clicking a nested source call selects it in the caller")
    case 223:
        smoke_expect(a.body_entry_key==s.helper.key && len(a.navigation)==2 && a.navigation[1].selected==s.selected,"Double-clicking a nested source call enters its body and remembers the call site")
    case 187,220:
        entry:=s.helper; if frame==220 { entry=s.main }
        smoke_expect(a.view_mode==.VisualCode && a.body_entry_key==entry.key && a.body_source.file==entry.source.file && a.body_source.offset==entry.source.offset,fmt.tprintf("Frame %d: expected %s body, got %s (selection %d, click target %d)",frame,entry.name,a.view_key,a.selected,node_at(a,current_graph(a),smoke_pointer)))
        smoke_expect(len(a.navigation)==1 && a.navigation[0].kind==.ProcedureRoot && a.navigation[0].visual_code_root_key==entry.key,"Entering a new selection retains its own procedure root as the parent")
    case 231:
        smoke_expect(a.drag_catalog && !a.viewing && a.active_graph==s.authored,"Pressing an editable catalog row keeps the original graph available for dragging")
    case 237:
        g:=current_graph(a); found:bool
        if g!=nil { for node in g.nodes { if node.kind==.Call && node.callee==s.helper.name { found=true } } }
        smoke_expect(g!=nil && g.id==s.authored && !g.read_only && found && !a.drag_catalog,"Dragging a procedure into the canvas creates its call in the original authored graph")
    case 260:
        source_view_smoke_whole_file(a,s)
        cnt:=source_outline_container(a)
        icons:bit_set[ui.Icon]
        for command in a.ui.commands {
            if command.clip!=cnt.body { continue }
            switch item in command.variant {
            case ui.Command_Icon: icons+={item.id}
            case ui.Command_Rect: smoke_expect(item.color!=a.ui.style.colors[.BORDER],"Outline rows have no button borders")
            case ui.Command_Text,ui.Command_Wire,ui.Command_Triangle,ui.Command_Image:
            }
        }
        smoke_expect(.PROCEDURE in icons && .TYPE in icons && .CONSTANT in icons && .COLLAPSED in icons,"Outline rows render the shared declaration icons and start collapsed")
        smoke_expect(a.source_side_tab==.Outline && len(a.source_outline.symbols)>100 && cnt.content_size.y>cnt.body.h,"Source defaults to its Outline tab with a real scrollbar for long symbol lists")
    case 267:
        source_outline_smoke_target(a,"scroll_symbol_99"); source_view_smoke_whole_file(a,s)
        s.outline_scroll=ui.get_container(&a.ui,"Source view").scroll
        smoke_expect(s.outline_scroll.y>0 && s.outline_scroll.x==0,"Outline jump reveals a distant line and resets horizontal scrolling")
        sidebar_smoke_capture(a,"source-outline-jump.png")
    case 275:
        smoke_expect(a.source_side_tab==.Inspector && ui.get_container(&a.ui,"Source view").scroll==s.outline_scroll,"Inspector tab preserves the source jump")
        source_view_smoke_whole_file(a,s)
    case 287:
        smoke_expect(a.source_side_tab==.Outline && source_outline_container(a).scroll.y>0 && ui.get_container(&a.ui,"Source view").scroll==s.outline_scroll,"Mouse wheel scrolls Outline independently of Source")
    case 294:
        smoke_expect(len(source_outline_visible(&a.source_outline))==len(a.source_outline.symbols),"Expand all reveals every Outline row")
        source_outline_smoke_target(a,"scroll_symbol_99")
    case 299:
        index:=source_outline_find(a.source_outline.symbols[:],"Record")
        smoke_expect(index>=0 && a.source_outline.symbols[index].collapsed,"Collapse all hides the type fields")
    case 302:
        index:=source_outline_find(a.source_outline.symbols[:],"Record")
        smoke_expect(index>=0 && !a.source_outline.symbols[index].collapsed,"Type disclosure reopens its fields")
    case 309:
        source_outline_smoke_target(a,"value"); source_view_smoke_whole_file(a,s)
        sidebar_smoke_capture(a,"source-outline-member.png")
    case 317:
        smoke_expect(a.view_mode==.Source && current_view_selection(a).kind==.Container && !relationships_view_available(a),"Clicking disabled Relationships after an Outline jump keeps the selected file in Source")
    case 324:
        source_view_smoke_whole_file(a,s); source_outline_smoke_target(a,"value")
    case 331:
        smoke_expect(a.source_view_content.whole_file && same_path(a.source_view_content.file,e.join_path(a.root,"other.odin")) && len(a.source_outline.symbols)==1 && a.source_outline.symbols[0].name=="other_symbol" && a.source_outline.selected==0,"Selecting a different file replaces the Outline without stale symbols")
    case 337:
        source_view_smoke_whole_file(a,s)
        smoke_expect(a.source_outline.selected==0 && a.source_view_target_line==0,"Reopening a file clears the other file's highlighted symbol")
    case 341:
        cnt:=ui.get_container(&a.ui,"Source view")
        smoke_expect(a.ui.autoscroll.target==cnt && cnt.scroll=={},"A middle click latches autoscroll and the neutral zone holds the code still")
    case 348:
        scroll:=ui.get_container(&a.ui,"Source view").scroll
        smoke_expect(scroll.x>0 && scroll.y>0,"Moving away from the origin scrolls both axes after releasing the wheel")
        sidebar_smoke_capture(a,"source-autoscroll.png")
    case 353:
        cnt:=ui.get_container(&a.ui,"Source view")
        smoke_expect(a.ui.autoscroll.target==cnt && cnt.scroll==s.paused_scroll,"Returning to the origin pauses at the current position")
    case 363:
        cnt:=ui.get_container(&a.ui,"Source view")
        smoke_expect(a.ui.autoscroll.target==cnt && cnt.scroll=={},"Reversing direction scrolls back to the start and stops at the file bounds")
    case 366,372,396:
        smoke_expect(a.ui.autoscroll.target==nil,"A second middle click or Escape stops autoscroll")
    case 369: smoke_expect(a.ui.autoscroll.target==ui.get_container(&a.ui,"Source view"),"Middle-click can start a fresh autoscroll gesture")
    case 376:
        smoke_expect(a.ui.autoscroll.target==source_outline_container(a),"Middle-click targets the Outline independently of the source text")
    case 383:
        smoke_expect(same_path(a.source_view_content.file,e.join_path(a.root,"other.odin")) && a.ui.autoscroll.target==nil,"Autoscroll stays inactive when the whole file fits")
    case 394:
        cnt:=catalog_tree_container(a)
        smoke_expect(a.ui.autoscroll.target==cnt && cnt.scroll.y>0 && cnt.scroll.x==0,"Moving beyond the Explorer still scrolls only its file tree")
        smoke_expect(ui.get_container(&a.ui,"Source view").scroll=={} && same_path(a.source_view_content.file,e.join_path(a.root,"other.odin")),"Autoscrolling the tree preserves the selected file and its reading position")
    case 415:
        ui.push_id(&a.ui,"Source and diagnostics")
        cnt:=ui.get_container(&a.ui,"Source preview lines"); ui.pop_id(&a.ui)
        smoke_expect(a.ui.autoscroll.target==cnt && cnt.scroll.y>0 && ui.get_container(&a.ui,"Source view").scroll=={},"The bottom preview scrolls independently of the main Source view")
    case 418:
        header:=ui.get_container(&a.ui,"Graph tabs"); checked:=false
        for command in a.ui.commands {
            if icon,ok:=command.variant.(ui.Command_Icon); ok && icon.id==.CHECK && ui.contains(header.rect,{icon.rect.x,icon.rect.y}) { checked=true; break }
        }
        smoke_expect(checked && a.definition_links_enabled && a.source_links.hovered && !source_link_smoke_text(a,"Plain text"),"Definition links starts checked and hovering a call works immediately")
    case 421:
        smoke_expect(!a.definition_links_enabled && !a.source_links.hovered && !a.source_view_content.whole_file && a.source_view_content.title=="look_here" && !source_link_smoke_text(a,"Procedure  ·  lookup"),"Unchecking Definition links disables hover and click navigation")
    case 427:
        smoke_expect(a.definition_links_enabled && source_link_smoke_text(a,"Procedure  ·  lookup") && source_link_smoke_text(a,"Read the sample value.") && source_link_smoke_text(a,"defs/provider.odin:4"),"Hover shows the imported procedure, its documentation and original file and line")
        content:=a.source_view_content; targets:=a.source_links.targets
        get :: proc(content:Source_Content,targets:map[int]Source_Definition,text:string,inner:int=0)->Source_Definition {
            return targets[content.first_offset+strings.index(content.text,text)+inner]
        }
        smoke_expect(get(content,targets,"lib.lookup").kind=="Package" && get(content,targets,"lib.Item",4).name=="Item","File-local import alias and qualified type resolve independently")
        smoke_expect(get(content,targets,"item = item").kind=="Parameter" && get(content,targets,"item = item",7).source.line==4,"Named argument labels and local arguments have distinct definitions")
        smoke_expect(get(content,targets,"lib.value").kind=="Variable" && get(content,targets,"lib.value",4).kind=="Field","A shadowing local resolves its field on the object's declared type")
        smoke_expect(get(content,targets,"// lib.lookup",7).source.file=="","Comments stay inert")
        sidebar_smoke_capture(a,"source-definition-hover.png")
    case 431,435:
        content:=a.source_view_content
        smoke_expect(content.whole_file && same_path(content.file,e.join_path(a.root,"defs","provider.odin")) && a.source_view_target_line==4,"Following the link opens the original file and highlights the definition")
        title,symbol:=editor_tab_caption(a)
        file,is_file:=symbol.(Catalog_Tree_Kind)
        smoke_expect(title=="provider.odin" && is_file && file==.File,"A definition link uses a file tab caption and icon")
        if frame==431 { smoke_expect(a.definition_links_enabled,"Definition links stays enabled across files"); break }
        smoke_expect(!a.definition_links_enabled,"Unchecking Definition links retains the navigation destination")
    case 440,449:
        smoke_expect(!a.source_view_content.whole_file && a.source_view_content.title=="look_here" && selected_catalog_entry(a)!=nil && selected_catalog_entry(a).name=="look_here","Back restores the exact declaration excerpt and its Explorer selection")
        smoke_expect(!a.definition_links_enabled && ui.get_container(&a.ui,"Source view").scroll==s.call_site_scroll,"Back with links disabled restores both pixel offsets, including the partially visible line")
    case 445:
        smoke_expect(a.source_view_content.whole_file && a.source_view_target_line==4 && ui.get_container(&a.ui,"Source view").scroll==s.definition_scroll,"Forward restores the definition and the position last read in its file")
    case 457:
        h:=&a.source_history
        smoke_expect(a.source_view_target_line==2 && h.index==len(h.entries)-1,"Following a different field after Back discards the old forward path")
    case 461,470:
        smoke_expect(a.source_view_target_line==4 && a.source_location.column>1,"A same-file parameter link has its own history position")
    case 465:
        title,symbol:=editor_tab_caption(a)
        smoke_expect(a.source_view_target_line==2 && a.source_outline.selected>0 && title==a.source_view_content.title && symbol==Catalog_Tree_Kind.File,
                     "Back restores the field highlight and its file workspace caption")
    case 474:
        smoke_expect(!a.show_inactive && !a.source_links.hovered && a.source_view_content.title=="browse_capture","A hidden Linux-only symbol stays inert in the open Windows-target source")
        smoke_expect(source_link_smoke_text(a,"Filters") && !source_link_smoke_text(a,"All kinds") && source_link_smoke_text(a,"Search name or package"),"Explorer starts with Filters collapsed and search visible")
        s.collapsed_tree_height=a.catalog_tree_area.h
    case 478,494:
        smoke_expect(source_link_smoke_text(a,"All kinds") && source_link_smoke_text(a,"Inactive") && source_link_smoke_text(a,"Search name or package"),"Expanding Filters reveals controls and keeps search visible")
        smoke_expect(a.catalog_tree_area.h<s.collapsed_tree_height,"The expanded section uses space above the file tree")
    case 485:
        smoke_expect(!source_link_smoke_text(a,"Inactive") && source_link_smoke_text(a,"Search name or package") && a.catalog_tree_area.h==s.collapsed_tree_height,"Collapsing Filters restores the tree height and keeps search visible")
        content:=a.source_view_content
        type_offset:=content.first_offset+strings.index(content.text,"Linux_Capture_Backend")
        smoke_expect(a.show_inactive && a.source_links.targets[type_offset].kind=="Type" && source_link_smoke_text(a,"Procedure  ·  linux_capture_init"),"Checking Inactive immediately enables both the Linux type and procedure in the open excerpt")
    case 488:
        content:=a.source_view_content
        smoke_expect(content.whole_file && same_path(content.file,e.join_path(a.root,"defs","capture_linux.odin")) && a.source_view_target_line==4,"Click opens the inactive procedure at its definition with Filters collapsed")
    case 501:
        smoke_expect(!a.show_inactive && !a.source_links.hovered && a.source_view_content.title=="browse_capture","Disabling Inactive again restores the original definition behavior")
    case 503:
        smoke_expect(a.popup==.MainMenu && a.main_menu.category==.File && source_link_smoke_text(a,"Open source…") && source_link_smoke_text(a,"Save") && source_link_smoke_text(a,"Ctrl+S"),"F10 opens the read-only File menu with Save")
        smoke_expect(!source_link_smoke_text(a,"New procedure…") && !source_link_smoke_text(a,"Build"),"Read-only menus omit authoring and build commands")
        smoke_expect(!source_link_smoke_text(a,"Save layout") && !source_link_smoke_text(a,"Export map"),"The File menu has one Save command")
        smoke_expect(capture_editor(a,e.join_path(e.metadata_dir(a.root),"file-menu.png")),"Capture the open File menu")
    case 504: smoke_expect(a.main_menu.category==.Help,"Left wraps from File to Help")
    case 505: smoke_expect(a.popup==.KeyboardHelp,"Enter opens the highlighted Help command")
    case 507: smoke_expect(a.popup==.None,"Escape dismisses the shortcut reference")
    case 509: smoke_expect(a.main_menu.category==.Edit && source_link_smoke_text(a,"Settings…"),"Hover switches an open menu")
    case 511: smoke_expect(a.popup==.None && a.ui.focus_id==0,"An outside click dismisses the menu without focusing the field underneath")
    case 513: smoke_expect(a.main_menu.selected==len(menu_explore_file)-1,"Up wraps to the last File command")
    case 514: smoke_expect(a.main_menu.selected==0,"Down wraps to the first File command")
    case 517:
        smoke_expect(a.popup==.None,"Dismissing a dropdown over the file tree consumes the right click")
    case 522: smoke_expect(a.main_menu.recent_open && a.main_menu.recent_selected==0,"Right opens Recent and highlights the newest location")
    case 523: smoke_expect(a.popup==.MainMenu && !a.main_menu.recent_open,"Escape returns to the File menu")
    case 527:
        smoke_expect(a.popup==.None && a.explore_only && same_path(a.root,s.recent_source),"Keyboard selection reopens read-only source with its own workspace")
    case 533:
        smoke_expect(a.main_menu.recent_open && same_path(a.recent_projects[0].root,s.recent_source),"Hover opens Recent in read-only mode with the active source first")
        smoke_expect(capture_editor(a,e.join_path(e.metadata_dir(s.recent_project),"open-recent.png")),"Capture the recent menu")
    case 537:
        smoke_expect(!a.explore_only && same_path(a.root,s.recent_project) && same_path(a.recent_projects[0].root,a.root),"Clicking a recent project restores authoring and promotes it to first")
    case 538:
        smoke_expect(a.source_find.open && a.ui.focus_id!=0 && a.ui.editor.id==u64(a.ui.focus_id),"Ctrl+F opens and focuses Find in Source")
    case 539:
        smoke_expect(a.source_find.current==1 && len(a.source_find.matches)==11 && source_link_smoke_text(a,"1 / 11"),"Find counts case-insensitive matches in the current file")
    case 540:
        smoke_expect(a.source_find.current==11 && source_link_smoke_text(a,"11 / 11"),"Shift+F3 wraps backward from the first match")
        cnt:=ui.get_container(&a.ui,"Source view")
        highlighted:=false
        for command in a.ui.commands {
            if rect,ok:=command.variant.(ui.Command_Rect); ok && rect.color==SOURCE_FIND_CURRENT &&
               ui.intersection(rect.rect,cnt.body).h>0 { highlighted=true; break }
        }
        smoke_expect(highlighted && cnt.scroll.y>0,"Find scrolls to and highlights the active match")
        smoke_expect(capture_editor(a,e.join_path(e.metadata_dir(a.root),"find-in-source.png")),"Capture the Find bar and visible matches")
    case 542: smoke_expect(a.source_find.current==1 && a.ui.focus_id!=0,"Enter wraps to the first match and keeps the Find field focused")
    case 544: smoke_expect(a.source_find.current==11 && a.ui.focus_id!=0,"Shift+Enter cycles backward")
    case 546: smoke_expect(a.source_find.current==10,"The previous-match arrow cycles backward")
    case 548: smoke_expect(!a.source_find.open,"The close button hides Find")
    case 551,555:
        smoke_expect(a.source_find.open && a.ui.focus_id!=0,"The header Find button opens and focuses the field")
        smoke_expect(source_find_smoke_highlighted(a) && source_link_smoke_text(a,"10 / 11"),"Find stays highlighted and keeps the search when open")
    case 553:
        cnt:=ui.get_container(&a.ui,"Source view")
        smoke_expect(!a.source_find.open && !source_find_smoke_highlighted(a) && a.ui.focus_id==0 &&
                     cnt.rect.y==i32(a.graph_workspace.y),"Clicking Find again clears the highlight and retracts the bar")
    case 556: smoke_expect(!a.source_find.open && a.ui.focus_id==0,"Escape closes Find and releases keyboard focus")
    case 557: smoke_expect(a.source_find.open && a.source_find.current==11,"F3 resumes the previous search")
    case 558: smoke_expect(!a.source_find.open && a.source_find.query.length==0,"A new tab has its own Find state")
    case 559: smoke_expect(a.source_find.open && a.source_find.current==11,"Returning to a tab restores its search")
    case 560:
        smoke_expect(a.source_find.current==0 && len(a.source_find.matches)==0 && source_link_smoke_text(a,"0 matches"),"Changing files refreshes matches")
    case 563,569:
        content:=a.source_view_content
        smoke_expect(a.view_mode==.Source && content.whole_file && same_path(content.file,s.shown_source.file) &&
                     a.source_view_target_line==s.shown_source.line,"Show source file opens the full file in Source and highlights the Inspector's line")
        smoke_expect(a.tabs.active!=s.graph_tab && len(a.tabs.items)==s.graph_tab_count+1,"A plain click on Show source file opens a separate tab")
        source_view_smoke_gutter(a,s.shown_source.line)
        if frame==563 {
            smoke_expect(capture_editor(a,e.join_path(e.metadata_dir(a.root),"show-source-file.png")),"Capture the new Source tab opened from the Inspector")
        }
    case 565:
        smoke_expect(procedure_root_view(a) && selected_catalog_entry(a)!=nil && selected_catalog_entry(a).source==s.shown_source,
                     "Returning to the original tab restores the inspected procedure")
    case 573:
        smoke_expect(a.popup==.NodeMenu && source_link_smoke_text(a,NODE_OPEN_SOURCE_LABEL) &&
                     a.node_menu.position==e.Vec2(s.menu_origin),"Right-clicking a node opens a menu at the pointer")
        smoke_expect(a.node_menu_source==s.menu_source && a.selected==s.selected,"The menu targets the right-clicked node and preserves the graph selection")
    case 574:
        smoke_expect(a.popup==.None && len(a.tabs.items)==s.graph_tab_count && a.selected==s.selected,"A click outside dismisses the node menu")
    case 581,585:
        loc:=s.menu_source if frame==581 else s.shown_source
        previous:=s.graph_tab_count if frame==581 else s.graph_tab_count+1
        smoke_expect(a.view_mode==.Source && a.tabs.active!=s.graph_tab && len(a.tabs.items)==previous+1 &&
                     a.source_view_content.whole_file && same_path(a.source_view_content.file,loc.file) &&
                     a.source_view_target_line==loc.line,"The action opens the full file in a separate Source tab at the target line")
        source_view_smoke_gutter(a,loc.line)
        if frame==581 {
            smoke_expect(capture_editor(a,e.join_path(e.metadata_dir(a.root),"node-source-tab.png")),"Capture the new Source tab with the graph tab still open")
        }
    case 578:
        smoke_expect(capture_editor(a,e.join_path(e.metadata_dir(a.root),"node-source-menu.png")),"Capture the node context menu")
    case 582:
        smoke_expect(a.view_mode==.VisualCode && a.selected==s.selected && a.selection[s.selected],"The graph tab restores its original selected node")
    case 586:
        fmt.println("Source view smoke passed, including opening node source in a new tab.")
        return true
    }
    return false
}
