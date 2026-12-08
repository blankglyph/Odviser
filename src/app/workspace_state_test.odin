package main

import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import e "../engine"
import gfx "../desktop"
import ui "../ui"

@test
workspace_copy_and_move_use_the_opened_project :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    home:=test_project_path(t)
    original:=e.join_path(home,"original")
    copy:=e.join_path(home,"original-copy")
    moved:=e.join_path(home,"moved")
    for root in ([]string{original,copy}) {
        if !testing.expect(t,os.make_directory_all(e.metadata_dir(root))==nil) { return }
        marker:="ORIGINAL" if root==original else "COPY"
        for name in ([]string{"first","second"}) {
            text:=fmt.tprintf("package sample\n%s :: proc() {} // %s\n",name,marker)
            if !testing.expect(t,os.write_entire_file(e.join_path(root,e.cat(name,".odin")),text)==nil) { return }
        }
    }
    init :: proc(root:string,explore:bool)->^Editor {
        a:=path_test_editor(root,ready=false)
        a.tabs.items[0].map_kind=.None; a.explore_only=explore
        a.view_mode=.Source; a.selection=make(map[e.Id]bool)
        mem.dynamic_arena_init(&a.session_arena)
        return a
    }
    done :: proc(a:^Editor) {
        path_test_close(a); release_source_state(a); destroy_source_outline(&a.source_outline)
        clear_catalog_tree_expansion(&a.catalog_expanded)
        mem.dynamic_arena_destroy(&a.session_arena)
    }
    for explore in ([2]bool{true,false}) {
        a:=init(original,explore); defer done(a)
        first:=e.unique_active_catalog_entry(a.catalog,e.cat(a.catalog.root,"::first"))
        if !testing.expect(t,first!=nil) { return }
        select_catalog_container(a,.File,first.source.file,first)
        bookmark:=Nav_Location{kind=.Body,body_entry_key=first.key,body_source=first.source}
        bookmark.call_query.origin=declaration_view_selection(first)
        append(&a.navigation,bookmark)
        a.mode_views[0].navigation=a.navigation
        a.mode_views[0].source_identity.file=first.source.file
        new_editor_tab(a)
        open_source(a,{file=e.join_path(original,"second.odin"),line=1})
        set_catalog_tree_expansion(&a.catalog_expanded,catalog_tree_path_key(.Directory,original),true)
        if !testing.expect_value(t,save_editor_workspace(a),"") { return }
        testing.expect(t,a.tabs.items[0].content.navigation[0].body_source.file==first.source.file)
        b:=init(copy,explore); defer done(b)
        if !testing.expect(t,os.copy_file(editor_workspace_path(b),editor_workspace_path(a))==nil) { return }
        load_editor_workspace(b)
        if !testing.expect(t,restore_editor_workspace(b) && len(b.tabs.items)==2) { return }
        testing.expect(t,strings.contains(b.source_text,"COPY") && same_path(b.source_location.file,e.join_path(copy,"second.odin")))
        testing.expect(t,b.catalog_expanded.states[catalog_tree_path_key(.Directory,copy)])
        // Saving again must preserve the unvisited tab without changing it in memory.
        if !testing.expect_value(t,save_editor_workspace(b),"") { return }
        switch_editor_tab(b,0)
        local:=e.unique_active_catalog_entry(b.catalog,e.cat(b.catalog.root,"::first"))
        if !testing.expect(t,local!=nil && len(b.navigation)==1 && len(b.mode_views[0].navigation)==1) { return }
        testing.expect(t,strings.contains(b.source_text,"COPY") && b.navigation[0].body_source==local.source)
        testing.expect(t,b.navigation[0].body_entry_key==local.key && b.mode_views[0].source_identity.file==local.source.file)
        testing.expect(t,b.mode_views[0].navigation[0].call_query.origin.entry_key==local.key)
    }
    if !testing.expect(t,os.rename(original,moved)==nil) { return }
    c:=init(moved,true); defer done(c)
    load_editor_workspace(c)
    if !testing.expect(t,restore_editor_workspace(c)) { return }
    testing.expect(t,strings.contains(c.source_text,"ORIGINAL") && same_path(c.source_location.file,e.join_path(moved,"second.odin")))
}

@test
workspace_rejects_stale_source_paths :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    home:=test_project_path(t)
    root:=e.join_path(home,"project")
    original:=e.join_path(home,"project-original")
    for dir in ([]string{root,original}) {
        if !testing.expect(t,os.make_directory_all(dir)==nil) { return }
    }
    old:=e.join_path(original,"main.odin")
    if !testing.expect(t,os.write_entire_file(old,"package sample\nOriginal :: 1\n")==nil) { return }
    a:=path_test_editor(root,ready=false); defer path_test_close(a)
    mem.dynamic_arena_init(&a.session_arena)
    defer { release_source_state(a); destroy_source_outline(&a.source_outline); mem.dynamic_arena_destroy(&a.session_arena) }
    tabs:=[2]Workspace_Tab_State{
        {mode=.Source,source_file=old,source_whole_file=true,source_location={file=old},
         selection={kind=.Container,container_kind=.File,path=old,entry_source={file=old}}},
        {mode=.Source,source_file="../project-original/main.odin",source_whole_file=true},
    }
    for invalid in ([]string{`{"version":1,"tabs":[{}],"left_width":123}`,`{"version":999,"tabs":[{}]}`,"{"}) {
        testing.expect_value(t,e.write_metadata_file(editor_workspace_path(a),transmute([]u8)invalid),"")
        load_editor_workspace(a)
        testing.expect(t,a.workspace_to_restore==nil && a.persistence.workspace_reset && !a.persistence.workspace_unreadable)
        testing.expect(t,strings.contains(persistence_notice(a),"workspace"))
    }
    testing.expect_value(t,write_editor_workspace(a),"")
    testing.expect(t,!a.persistence.workspace_reset)
    load_editor_workspace(a)
    testing.expect(t,a.workspace_to_restore!=nil && a.workspace_to_restore.version==WORKSPACE_STATE_VERSION)
    data,err:=json.marshal(Workspace_State{version=WORKSPACE_STATE_VERSION,tabs=tabs[:]})
    if !testing.expect(t,err==nil && e.write_metadata_file(editor_workspace_path(a),data)=="") { return }
    load_editor_workspace(a)
    if !testing.expect(t,restore_editor_workspace(a)) { return }
    testing.expect(t,a.source_text=="" && a.source_location.file=="" && a.source_view_selection.path=="" &&
                     a.source_view_selection.entry_source.file=="")
    switch_editor_tab(a,1)
    testing.expect(t,a.source_text=="" && !a.source_view_content.available)

    // A real dependency may still be opened outside the project. A missing
    // local file must never fall back to that dependency's same-named file.
    catalog:=e.Catalog{}
    append(&catalog.sources,e.Catalog_Source{path=old})
    paths:=Workspace_Paths{root=root,catalog=&catalog}
    testing.expect_value(t,workspace_file(&paths,old),old)
    testing.expect_value(t,workspace_file(&paths,"./main.odin"),e.join_path(root,"main.odin"))
    testing.expect_value(t,workspace_file(&paths,e.join_path(root,"unindexed.odin")),"")
}

@test
workspace_save_reopens_tabs_and_filters :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)

    home:=test_project_path(t)
    root:=e.join_path(home,"project")
    if !testing.expect(t,os.make_directory_all(root)==nil) { return }
    file:=e.join_path(root,"main.odin")
    if !testing.expect(t,os.write_entire_file(file,"package main\n\nhelper :: proc() {}\nmain :: proc() { helper() }\n")==nil) { return }

    init :: proc(a:^Editor,home,root:string) {
        a.local_root=home; a.root=root
        a.canvas={0,0,1000,650}; a.graph_workspace=a.canvas
        a.selection=make(map[e.Id]bool)
        mem.dynamic_arena_init(&a.session_arena)
        mem.dynamic_arena_init(&a.view_arena)
        ui.init(&a.ui,nil,nil)
    }
    dispose :: proc(a:^Editor) {
        clear_editor_tabs(a)
        release_source_state(a); delete(a.source_history.entries)
        destroy_source_outline(&a.source_outline)
        clear_catalog_tree_expansion(&a.catalog_expanded)
        clear_catalog_tree_expansion(&a.catalog_filter_expanded)
        ui.destroy(&a.ui)
        mem.dynamic_arena_destroy(&a.view_arena)
        mem.dynamic_arena_destroy(&a.session_arena)
    }
    a:=new(Editor)
    init(a,home,root); defer dispose(a)
    a.project=e.new_project()
    graph:=e.create_graph(&a.project,"editable",".","main")
    catalog:=e.build_catalog(root,&a.project.config)
    a.catalog=&catalog
    main:=e.unique_active_catalog_entry(a.catalog,e.cat(catalog.root,"::main"))
    if !testing.expect(t,main!=nil) { return }
    ensure_editor_tab(a)
    open_graph(a,graph)
    current_graph(a).pan={41,-12}; current_graph(a).zoom=.8

    new_editor_tab(a)
    a.view_mode=.Relationships; a.preferred_view_mode=.Relationships
    a.relation_depth=3; a.group_by_file=true
    first_filters:=e.Relationship_Filter{.Call,.Type}
    a.relationship_filters=first_filters
    open_declaration_relationships(a,main)
    a.view.pan={16,42}; a.view.zoom=.75

    new_editor_tab(a)
    a.preferred_view_mode=.Source
    select_catalog_container(a,.File,file)
    source_follow_definition(a,source_entry_definition(main,a.catalog))
    a.definition_links_enabled=false
    a.source_side_tab=.Inspector
    a.source_view_target_line=4
    ui.get_container(&a.ui,"Source view").scroll={120,22}

    new_editor_tab(a)
    a.tabs.items[a.tabs.active].map_kind=.MemoryOverview
    a.cleanup_review.page=.Overview
    a.cleanup_review.overview_section=.Warnings
    warnings:=&a.cleanup_review.lists[.Warnings]
    warnings.filter.group=.File
    warnings.filter.level=.Confirmed
    warnings.filter.intentional_only=true

    new_editor_tab(a)
    a.view_mode=.Relationships; a.preferred_view_mode=.Relationships
    a.relation_depth=1; a.group_by_file=false
    a.relationship_filters=e.Relationship_Filter{}
    open_declaration_relationships(a,main)
    a.view.pan={-25,69}; a.view.zoom=.69
    a.graph_sidebar_open=true; a.graph_sidebar_width=240
    a.left_width=305; a.right_width=310; a.bottom_height=180; a.memory_details_share[.Overview]=0.62; a.reset_label_width=570
    text_set(&a.query,"main"); text_set(&a.filter_package,"main"); text_set(&a.filter_tag,"review")
    a.include_tests=true; a.show_inactive=true
    a.hidden_catalog_kinds={.Type}; a.catalog_filters_open=true; a.favorite_only=true
    root_key:=catalog_tree_path_key(.Directory,root)
    set_catalog_tree_expansion(&a.catalog_expanded,root_key,false)
    set_catalog_tree_expansion(&a.catalog_filter_expanded,root_key,true)
    catalog_tree_container(a).scroll={0,44}
    if !testing.expect_value(t,save_editor(a),"") { return }

    b:=new(Editor)
    init(b,home,root); defer dispose(b)
    disk,err:=e.load_project(root)
    if !testing.expect_value(t,err,"") { return }
    testing.expect(t,disk.workspace.left_width==305 && disk.workspace.right_width==310 && disk.workspace.bottom_height==180)
    b.project=disk
    load_editor_workspace(b)
    if !testing.expect(t,b.workspace_to_restore!=nil,"The workspace JSON decodes into restorable tabs") { return }
    testing.expect(t,b.memory_details_share[.Overview]==0.62 && b.memory_details_share[.Map]==0 && b.reset_label_width==570)
    job:=e.Job{preview_ready=true,finished=true,catalog=e.build_catalog(root,&b.project.config)}
    b.index_job=&job
    service_index_job(b)
    b.index_job=nil
    if !testing.expect(t,len(b.tabs.items)==5 && b.tabs.active==4 && relation_view(b)) { return }
    file_tab:=b.tabs.items[2]
    testing.expect(t,file_tab.workspace_tab!=nil && file_tab.workspace_tab.selection.entry_key=="" &&
                   same_path(file_tab.workspace_tab.selection.path,file),"The inactive tab retains only its file selection")
    symbol,is_file:=file_tab.symbol.(Catalog_Tree_Kind)
    testing.expect(t,is_file && symbol==.File,"A whole-file Source tab displays its file icon before activation")
    testing.expect(t,b.relation_focus==main.key && active_relationship_filters(b)=={} && !b.group_by_file && b.relation_depth==1)
    testing.expect(t,b.view.pan=={-25,69} && b.view.zoom==.69)
    testing.expect(t,text_get(&b.query)=="main" && text_get(&b.filter_package)=="main" && text_get(&b.filter_tag)=="review")
    testing.expect(t,b.include_tests && b.show_inactive && b.catalog_filters_open && b.favorite_only && b.hidden_catalog_kinds=={.Type})
    testing.expect(t,!b.catalog_expanded.states[root_key] && b.catalog_filter_expanded.states[root_key] && catalog_tree_container(b).scroll.y==44)
    testing.expect(t,b.graph_sidebar_open && b.graph_sidebar_width==240)

    // Exiting from a clean project saves panel changes and unvisited tabs.
    before,_:=os.read_entire_file(e.project_path(root),context.allocator)
    b.left_width=351; b.bottom_height=195
    if !testing.expect(t,!b.dirty) || !testing.expect_value(t,save_editor_on_leave(b),"") { return }
    after,_:=os.read_entire_file(e.project_path(root),context.allocator)
    testing.expect(t,string(before)==string(after),"Workspace-only autosave leaves the project document intact")
    b.left_width=305; b.bottom_height=180
    load_editor_workspace(b)
    if !testing.expect(t,restore_editor_workspace(b) && len(b.tabs.items)==5) { return }
    testing.expect(t,b.left_width==351 && b.bottom_height==195)

    switch_editor_tab(b,3)
    testing.expect(t,cleanup_tab_active(b))
    warning_filter:=b.cleanup_review.lists[.Warnings].filter
    testing.expect(t,b.cleanup_review.page==.Overview && warning_filter.group==.File &&
                     warning_filter.level==.Confirmed && warning_filter.intentional_only)
    switch_editor_tab(b,2)
    testing.expect(t,b.view_mode==.Source && b.source_view_content.whole_file && same_path(b.source_view_content.file,file))
    title,active_symbol:=editor_tab_caption(b)
    active_icon,active_is_file:=active_symbol.(Catalog_Tree_Kind)
    testing.expect(t,title=="main.odin" && active_is_file && active_icon==.File,
                   "Activating the Source tab keeps the same file icon")
    testing.expect(t,b.source_view_target_line==4 && !b.definition_links_enabled && b.source_side_tab==.Inspector)
    testing.expect(t,b.source_outline.selected>0 && selected_catalog_entry(b)==nil,
                   "The reopened definition jump keeps its outline selection and file caption")
    testing.expect(t,ui.get_container(&b.ui,"Source view").scroll=={120,22})
    switch_editor_tab(b,1)
    testing.expect(t,relation_view(b) && b.relation_focus==main.key && active_relationship_filters(b)==first_filters && b.group_by_file && b.relation_depth==3)
    testing.expect(t,b.view.pan=={16,42} && b.view.zoom==.75)
    switch_editor_tab(b,0)
    g:=current_graph(b)
    testing.expect(t,b.view_mode==.VisualCode && g!=nil && g.id==graph && g.pan=={41,-12} && g.zoom==.8)

    b.explore_only=true
    if !testing.expect_value(t,save_editor(b),"") { return }
    testing.expect(t,os.exists(e.join_path(e.metadata_dir(root),"exploration-workspace.json")) &&
                     os.exists(e.join_path(e.metadata_dir(root),"workspace.json")))

    b.explore_only=false
    switch_editor_tab(b,2)
    b.definition_links_enabled=true
    text_set(&b.query,"helper")
    other:=e.join_path(home,"other")
    defer { e.destroy_job(b.index_job); e.destroy_syntax_store(&b.syntax_store); release_document_arena(b) }
    if !testing.expect(t,os.make_directory_all(other)==nil && !b.dirty) { return }
    if !testing.expect(t,open_project_directory(b,other),b.status) { return }
    stored,_:=os.read_entire_file(e.join_path(e.metadata_dir(root),"workspace.json"),context.allocator)
    outgoing:Workspace_State
    if !testing.expect(t,json.unmarshal(stored,&outgoing)==nil && len(outgoing.tabs)==5) { return }
    testing.expect(t,outgoing.active_tab==2 && outgoing.search=="helper" && outgoing.tabs[2].definition_links)
    data,_:=os.read_entire_file(e.project_path(root),context.allocator)
    testing.expect(t,string(data)==string(before),"Switching a clean project saves its workspace without touching the project document")
}


@test
workspace_reopens_arena_resets_with_selected_site :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    home:=odviser_home()
    root:=test_project_path(t)
    source:=e.join_path(root,"source")
    if !testing.expect(t,os.make_directory_all(source)==nil) { return }
    fixture :: `package fixture
import "core:mem"
run :: proc() {
    pool:mem.Dynamic_Arena
    mem.dynamic_arena_init(&pool)
    _=new(int,mem.dynamic_arena_allocator(&pool))
    mem.dynamic_arena_free_all(&pool)
}
`
    if !testing.expect(t,os.write_entire_file(e.join_path(source,"main.odin"),fixture)==nil) { return }

    for cache_hit in ([2]bool{false,true}) {
        a:=path_test_editor(source,ready=false)
        a.local_root=home; a.explore_only=true
        a.selection=make(map[e.Id]bool)
        mem.dynamic_arena_init(&a.session_arena)
        defer { path_test_close(a); mem.dynamic_arena_destroy(&a.session_arena) }

        if !cache_hit {
            a.cleanup_review.page=.Resets
            if !testing.expect_value(t,save_editor_workspace(a),"") { return }
        }
        load_editor_workspace(a)
        if !testing.expect(t,restore_editor_workspace(a) && cleanup_tab_active(a)) { return }
        await_memory_review(a)
        v:=&a.cleanup_review
        if !testing.expect(t,v.ready && v.cache_hit==cache_hit && v.page==.Resets && len(v.index.resets)>0) { return }
        testing.expectf(t,v.reset==0,"The first reset is selected on reopen (cache hit: %v)",cache_hit)

        ui.begin(&a.ui); reset_test_panel(a); ui.end(&a.ui)
        site:=v.index.resets[0].site
        entry:=a.catalog.entries[site.entry]
        heading:=fmt.tprintf("%s   /   %s.%s",site.label,entry.package_name,entry.name)
        testing.expectf(t,reset_test_texts(a)[heading],"The selected reset details are shown on reopen (cache hit: %v)",cache_hit)
    }
}


@test
window_placement_save_and_load :: proc(t:^testing.T) {
    context.allocator=context.temp_allocator
    home:=test_project_path(t)
    testing.expect(t,load_window_placement(home)==nil)
    for maximized in ([2]bool{true,false}) {
        expected:=gfx.Window_Placement{width=1000,height=720,maximized=maximized}
        if !testing.expect_value(t,save_window_placement(home,expected),"") { return }
        actual,ok:=load_window_placement(home).?
        testing.expect(t,ok && actual==expected)
    }
}

@test
workspace_restores_legacy_highlight_as_file_tab :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_call_fates",ready=false); defer path_test_close(a)
    defer { release_source_state(a); destroy_source_outline(&a.source_outline); mem.dynamic_arena_destroy(&a.session_arena) }
    mem.dynamic_arena_init(&a.session_arena)
    entry:=e.unique_active_catalog_entry(a.catalog,e.cat(a.catalog.root,"::two_callers"))
    if !testing.expect(t,entry!=nil) { return }

    source:=entry.source
    saved:=[2]Workspace_Tab_State{
        {title=entry.name,mode=.Source,source_file=source.file,source_whole_file=true,
            source_target=source.line,source_location=source,outline_symbol=entry.name,outline_symbol_kind=entry.kind,
            selection={kind=.Container,container_kind=.File,path=source.file,entry_key=entry.key,entry_source=source}},
        {title="Memory overview",mode=.Source,map_kind=.MemoryOverview},
    }
    state:=Workspace_State{version=WORKSPACE_STATE_VERSION,active_tab=1,tabs=saved[:]}
    stage_editor_workspace(a,&state)
    if !testing.expect(t,restore_editor_workspace(a)) { return }
    testing.expect(t,a.tabs.items[0].symbol==Catalog_Tree_Kind.File && strings.has_suffix(a.tabs.items[0].title,".odin"))
    switch_editor_tab(a,0)
    title,symbol:=editor_tab_caption(a)
    testing.expect(t,a.source_view_content.whole_file && title==a.source_view_content.title && symbol==Catalog_Tree_Kind.File)
    testing.expect(t,a.source_outline.selected>0 && a.source_view_target_line==source.line)
    testing.expect(t,selected_catalog_entry(a)==nil && a.source_view_selection.entry_key=="")
    testing.expect(t,!visual_code_view_available(a) && !relationships_view_available(a))
}
