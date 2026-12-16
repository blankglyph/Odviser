package main

import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import e "../engine"
import ui "../ui"

@test
source_links_prefer_active_definitions_and_only_follow_unique_inactive_names :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    catalog:e.Catalog
    config:=e.Config{target="windows_amd64"}
    state:=e.Index_State{catalog=&catalog,config=&config}
    fixture:=[]struct{path,text:string}{
        {"capture_linux.odin","linux_init :: proc() {}\nshared :: 1\nother_os :: 2\nconflict :: 3\n"},
        {"capture_windows.odin","shared :: 4\nconflict :: 5\n"},
        {"capture_darwin.odin","other_os :: 6\nshared :: 7\n"},
        {"caller.odin","conflict :: 8\nrun :: proc() { linux_init(); _ = shared; _ = other_os; _ = conflict }\n"},
    }
    for item in fixture {
        file,err:=e.parse_source_file(item.path,e.cat("package fixture\n",item.text))
        if !testing.expect(t,err=="",err) { return }
        append(&catalog.files,file)
        for decl in file.decls { e.index_declaration(&state,file,decl) }
    }
    content:=source_content_for_entry(&catalog.entries[len(catalog.entries)-1])
    targets:=make(map[int]Source_Definition)
    for enabled in ([2]bool{false,true}) {
        clear(&targets)
        build_source_links(&catalog,content,&targets,enabled)
        at :: proc(content:Source_Content,name:string)->int { return content.first_offset+strings.index(content.text,name) }
        linux:=targets[at(content,"linux_init")]
        testing.expect(t,(linux.source.file!="")==enabled)
        if enabled { testing.expect(t,linux.source.file=="capture_linux.odin") }
        testing.expect(t,targets[at(content,"shared")].source.file=="capture_windows.odin")
        testing.expect(t,targets[at(content,"other_os")].source.file=="")
        testing.expect(t,targets[at(content,"conflict")].source.file=="")
    }
}

@test
source_links_keep_lexical_bindings_and_original_token_offsets :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    text:="package fixture\r\nMode :: enum { Ready, Busy }\r\nItem :: struct { mode: Mode }\r\nwork :: proc(items: []Item, mode: Mode) {\r\n\tmode = .Ready\r\n\tif items[0].mode == .Busy {\r\n\t\tmode := 7\r\n\t\t_ = mode // λ\r\n\t}\r\n\t_ = mode\r\n\t_ = missing.mode\r\n}\r\n"
    file,err:=e.parse_source_file("links-test.odin",text)
    if !testing.expect(t,err=="",err) { return }
    catalog:e.Catalog; config:e.Config
    append(&catalog.files,file)
    state:=e.Index_State{catalog=&catalog,config=&config}
    for decl in file.decls { e.index_declaration(&state,file,decl) }
    entry:=&catalog.entries[len(catalog.entries)-1]
    fragment:=source_content_for_entry(entry)
    targets:=make(map[int]Source_Definition)
    build_source_links(&catalog,fragment,&targets)
    testing.expect_value(t,targets[strings.index(text,"Ready")].kind,"Enum member")
    testing.expect_value(t,targets[strings.index(text,"mode: Mode")].kind,"Field")
    inner:=targets[strings.index(text,"mode //")].source
    outer:=targets[strings.index(text,"mode\r\n\t_ = missing")].source
    testing.expect_value(t,targets[outer.offset].binding_number,1)
    testing.expect_value(t,targets[inner.offset].binding_number,2)
    testing.expect(t,targets[strings.index(text,".Ready")+1].source.line==2)
    testing.expect(t,targets[strings.index(text,".Busy")+1].name=="Busy")
    testing.expect(t,targets[strings.index(text,"].mode")+2].kind=="Field")
    testing.expect(t,targets[strings.index(text,"mode //")].source.line==7)
    testing.expect(t,targets[strings.index(text,"mode\r\n\t_ = missing")].source.line==4)
    testing.expect(t,targets[strings.index(text,"missing.mode")+8].source.file=="")
    lines,spans:=source_highlight_lines(fragment.text)
    for line,i in lines { for span in spans[i] {
        if span.token_offset==0 { continue }
        raw:=fragment.first_offset+span.token_offset-1
        testing.expect(t,line[span.start:span.end]==text[raw:raw+span.end-span.start])
    } }
    clear(&targets)
    fragment.text="different text"
    build_source_links(&catalog,fragment,&targets)
    testing.expect(t,len(targets)==0,"Stale index offsets cannot become clickable")
}

when ODIN_TEST {
    @test
    source_definition_navigation_reveals_active_explorer_row :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena
        mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t)
        root:=persistence_fixture(t,home)
        caller:=e.join_path(root,"main.odin")
        destination:=e.join_path(root,"run.odin")
        if !testing.expect(t,os.write_entire_file(caller,"package sample\nmain :: proc() { run() }\n")==nil &&
                os.write_entire_file(destination,"package sample\nrun :: proc() {}\n")==nil) { return }
        a:=layout_test_open(t,home,root); defer switch_test_close(a)
        main:=e.unique_active_catalog_entry(a.catalog,e.cat(a.catalog.root,"::main"))
        if !testing.expect(t,main!=nil) { return }
        a.preferred_view_mode=.Source
        select_catalog_declaration(a,main)
        source_history_record(a,{})
        text_set(&a.query,"main")
        active_tab:=a.tabs.active

        draw_tree :: proc(a:^Editor) {
            ui.begin(&a.ui)
            _=ui.begin_window(&a.ui,"Catalog",{0,0,280,140},{.NO_TITLE,.NO_SCROLL})
            catalog_tree_ui(a)
            ui.end_window(&a.ui); ui.end(&a.ui)
        }
        expect_highlight :: proc(t:^testing.T,a:^Editor,label:string) {
            draw_tree(a)
            body:=a.catalog_tree_area
            for cmd in a.ui.commands {
                text,ok:=cmd.variant.(ui.Command_Text)
                if !ok || text.str!=label || !ui.contains(body,text.pos) { continue }
                for item in a.ui.commands {
                    rect,filled:=item.variant.(ui.Command_Rect)
                    if filled && item.clip==body && rect.color==a.ui.style.colors[.SELECTION_BG] && ui.contains(rect.rect,text.pos) { return }
                }
            }
            testing.expectf(t,false,"Expected the Explorer to reveal and highlight %s",label)
        }
        draw_tree(a)
        root_key:=catalog_tree_path_key(.Directory,root)
        set_catalog_tree_expansion(&a.catalog_filter_expanded,root_key,false)
        targets:=make(map[int]Source_Definition)
        content:=a.source_view_content
        build_source_links(a.catalog,content,&targets)
        link:=targets[content.first_offset+strings.index(content.text,"run()")]
        if !testing.expect(t,link.source.file!="" && same_path(link.source.file,destination)) { return }
        source_follow_definition(a,link)
        source_history_record(a,{})
        expect_highlight(t,a,"run.odin")
        testing.expect(t,a.source_view_content.whole_file && !visual_code_view_available(a))

        set_catalog_tree_expansion(&a.catalog_filter_expanded,root_key,false)
        source_history_move(a,-1)
        expect_highlight(t,a,"main")
        source_history_move(a,1)
        expect_highlight(t,a,"run.odin")
        testing.expect(t,a.tabs.active==active_tab && len(a.tabs.items)==1 && text_get(&a.query)=="main")
    }
}
