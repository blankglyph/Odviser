package main

import "core:fmt"
import "core:mem"
import "core:os"
import "core:testing"
import "core:strings"
import gfx "../desktop"
import e "../engine"
import ui "../ui"

@test
package_cards_include_empty_files_and_respect_visibility :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_project_path(t)
    a:=Editor{root=root,project=e.new_project(),view_mode=.Relationships,canvas={0,0,1000,700}}
    mem.dynamic_arena_init(&a.view_arena); defer mem.dynamic_arena_destroy(&a.view_arena)
    a.project.config.target="linux_amd64"
    for dir in ([]string{"a","b","c","d"}) {
        path:=e.join_path(root,dir)
        testing.expect(t,os.make_directory_all(path)==nil)
        source:="package shared\n"
        if dir=="b" { source="package shared\nimport sibling \"../a\"\n" }
        testing.expect(t,os.write_entire_file(e.join_path(path,"shared.odin"),source)==nil)
    }
    for i in 0..<22 {
        name:=fmt.aprintf("unit_%02d.odin",i)
        testing.expect(t,os.write_entire_file(e.join_path(root,"a",name),"package shared\n")==nil)
    }
    for name in ([]string{"extra_test.odin","extra_windows.odin"}) {
        testing.expect(t,os.write_entire_file(e.join_path(root,"a",name),"package shared\n")==nil)
    }
    catalog:=e.build_catalog(root,&a.project.config)
    a.catalog=&catalog
    for grouped in ([]bool{false,true}) {
        a.group_by_file=grouped
        open_relations(&a,.Import)
        if !testing.expect(t,len(a.view.nodes)==4 && len(a.package_cards)==4) { return }
        testing.expect(t,len(a.view.links)==1 && !a.relationship_files.active && len(a.relationship_files.frames)==0)
        set_relationship_file_grouping(&a,!grouped)
        testing.expect(t,a.group_by_file==grouped && projected_layout_key(&a)==a.view_key)
        for &node,i in a.view.nodes {
            card:=a.package_cards[node.id]
            testing.expect(t,!node.collapsed && len(card.files)>0 && card.files[0]=="shared.odin")
            if node.value=="a" {
                testing.expect(t,len(card.files)==23 && card.files[22]=="unit_21.odin" && card.rows==12)
                testing.expect_value(t,package_file_at(card,{PACKAGE_COLUMN_WIDTH+15,PACKAGE_FILES_TOP+5}),"unit_11.odin")
                testing.expect_value(t,package_file_at(card,{PACKAGE_COLUMN_WIDTH+15,PACKAGE_FILES_TOP+11*PACKAGE_ROW_HEIGHT+5}),"")
                r:=node_rect(&a,&a.view,&node)
                testing.expect(t,node_at(&a,&a.view,{r.x+r.width-8,r.y+r.height-8})==node.id)
                node.collapsed=true
                testing.expect(t,node_rect(&a,&a.view,&node).height==PACKAGE_COMPACT_HEIGHT*a.view.zoom)
                node.collapsed=false
            } else { testing.expect(t,len(card.files)==1) }
            r:=node_rect(&a,&a.view,&node)
            for &other in a.view.nodes[i+1:] { testing.expect(t,!gfx.overlaps(r,node_rect(&a,&a.view,&other))) }
        }
    }
    a.canvas={0,0,480,300}
    frame_relationship_view(&a,"")
    testing.expect(t,a.view.zoom>=0.6)
    frame_graph(&a,false)
    testing.expect(t,a.view.zoom<0.6)
    a.show_inactive=true; a.include_tests=true
    open_relations(&a,.Import)
    for node in a.view.nodes {
        if node.value=="a" { testing.expect(t,len(a.package_cards[node.id].files)==25) }
    }
}

@test
package_double_click_opens_exact_file_and_keeps_map :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_project_path(t)
    if !testing.expect(t,os.make_directory_all(root)==nil) { return }
    for i in 0..<20 {
        path:=e.join_path(root,fmt.aprintf("file_%02d.odin",i))
        if !testing.expect(t,os.write_entire_file(path,"package sample\n")==nil) { return }
    }
    a:=path_test_editor(root,ready=false)
    mem.dynamic_arena_init(&a.session_arena); defer mem.dynamic_arena_destroy(&a.session_arena)
    defer path_test_close(a); defer release_source_state(a); defer destroy_source_outline(&a.source_outline)
    a.project=e.new_project(); a.selection=make(map[e.Id]bool)
    a.tabs.items[0].map_kind=.Packages
    a.view_mode=.Relationships; a.preferred_view_mode=.Relationships; a.group_by_file=true
    open_relations(a,.Import)
    if !testing.expect(t,len(a.view.nodes)==1) { return }
    saved:=gfx.state; defer { gfx.state=saved }
    click :: proc(a:^Editor,local:e.Vec2,clicks:u8) {
        gfx.state={}
        gfx.pointer_event(world_to_screen(a,&a.view,a.view.nodes[0].position+local))
        gfx.button_event(.LEFT,true,clicks)
        canvas_input(a)
        gfx.state.presses={}
        gfx.button_event(.LEFT,false)
        canvas_input(a)
    }
    a.view.zoom=0.83
    target:=e.Vec2{PACKAGE_COLUMN_WIDTH+38,PACKAGE_FILES_TOP+2.5*PACKAGE_ROW_HEIGHT}
    click(a,target,1)
    testing.expect(t,a.tabs.request.kind==.None && a.selected==a.view.nodes[0].id)
    node:=&a.view.nodes[0]
    header:=e.Vec2{42,15}
    over_header:=package_hover(a,&a.view,world_to_screen(a,&a.view,node.position+header))
    over_file:=package_hover(a,&a.view,world_to_screen(a,&a.view,node.position+target))
    testing.expect(t,over_file.file==12 && over_header.file== -1)
    testing.expect_value(t,a.pinned_imports,over_file)
    click(a,target+e.Vec2{0,PACKAGE_ROW_HEIGHT},2)
    testing.expect(t,a.tabs.request.kind==.None && a.relation_focus=="" && a.pinned_imports.file==13)
    click(a,header,1)
    testing.expect_value(t,a.pinned_imports,over_header)
    // A drag that leaves the click tolerance must not pin its starting row.
    gfx.state={}
    point:=world_to_screen(a,&a.view,node.position+target)
    gfx.pointer_event(point); gfx.button_event(.LEFT,true); canvas_input(a)
    gfx.state.presses={}
    gfx.pointer_event(point+gfx.Vector2{9,0}); gfx.button_event(.LEFT,false); canvas_input(a)
    testing.expect_value(t,a.pinned_imports,over_header)
    click(a,screen_to_world(a,&a.view,{10,10})-node.position,1)
    testing.expect(t,a.pinned_imports.id==0)
    click(a,target,1); click(a,target,2)
    if !testing.expect(t,a.tabs.request.kind==.SourceFile) { return }
    service_editor_tab_request(a)
    testing.expect(t,a.view_mode==.Source && a.source_view_content.whole_file && a.source_location.line==1)
    testing.expect(t,same_path(a.source_view_content.file,e.join_path(root,"file_12.odin")))
    testing.expect(t,len(a.tabs.items)==2 && a.tabs.items[0].map_kind==.Packages)
    switch_editor_tab(a,0)
    if !testing.expect(t,relation_view(a) && len(a.view.nodes)==1 && a.view.zoom==0.83) { return }
    click(a,{42,15},1); click(a,{42,15},2)
    testing.expect(t,a.relation_focus==a.view.nodes[0].callee && a.tabs.request.kind==.None)
}

@test
package_imports_follow_visible_files_and_targets :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_project_path(t)
    a:=Editor{root=root,project=e.new_project(),view_mode=.Relationships,canvas={0,0,1350,720},group_by_file=true}
    mem.dynamic_arena_init(&a.view_arena); defer mem.dynamic_arena_destroy(&a.view_arena)
    a.project.config.target="linux_amd64"
    for dir in ([]string{"route","storage"}) {
        path:=e.join_path(root,dir)
        testing.expect(t,os.make_directory_all(path)==nil)
        testing.expect(t,os.write_entire_file(e.join_path(path,"data.odin"),e.cat("package ",dir,"\n"))==nil)
    }
    for item in ([][2]string{
        {"app.odin","import \"route\"\nimport \"storage\"\n"},
        {"config.odin",""},
        {"dispatch.odin","import r \"route\"\n"},
        {"dispatch_test.odin","import \"route\"\n"},
        {"dispatch_windows.odin","import \"storage\"\n"},
        {"manifest.odin","import \"storage\"\n"},
    }) {
        testing.expect(t,os.write_entire_file(e.join_path(root,item[0]),e.cat("package depot\n",item[1]))==nil)
    }
    catalog:=e.build_catalog(root,&a.project.config)
    a.catalog=&catalog
    // Repeated imports in one file should not double the arrow.
    for rel in catalog.relations {
        if rel.kind==.Import && rel.label=="route" && rel.source.file==e.join_path(root,"app.odin") {
            append(&catalog.relations,rel)
            break
        }
    }
    open_relations(&a,.Import)
    if !testing.expect(t,len(a.view.links)==2) { return }
    for link in a.view.links {
        from,to:=e.node_by_id(&a.view,link.from_node),e.node_by_id(&a.view,link.to_node)
        card:=a.package_cards[from.id]
        sites:=card.imports[to.id]
        if !testing.expect(t,len(sites)==2) { return }
        seen:bit_set[0..=5]
        for site in sites {
            seen+={site.file}
            source,target:=node_rect(&a,&a.view,from),node_rect(&a,&a.view,to)
            arrow:=package_arrow(source,target,card,site.file,a.view.zoom)
            local:=screen_to_world(&a,&a.view,arrow.origin)-from.position
            testing.expect_value(t,package_file_at(card,local),card.files[site.file])
            testing.expect(t,arrow.shape.tip.x==target.x || arrow.shape.tip.x==target.x+target.width)
        }
        if to.name=="route" { testing.expect(t,seen=={0,2}) }
        else { testing.expect(t,to.name=="storage" && seen=={0,3}) }
    }
    a.include_tests=true; a.show_inactive=true
    open_relations(&a,.Import)
    for link in a.view.links { testing.expect(t,len(a.package_cards[link.from_node].imports[link.to_node])==3) }
}

@test
package_arrow_starts_in_its_column_at_any_zoom :: proc(t:^testing.T) {
    card:=Package_Card{rows=10,size={560,314}}
    card.files=make([dynamic]string,20); defer delete(card.files)
    card.files[3]="first.odin"; card.files[13]="second.odin"
    for zoom in ([3]f32{0.35,1,2}) {
        source:=gfx.Rectangle{80,30,card.size.x*zoom,card.size.y*zoom}
        for target_x in ([3]f32{80-340*zoom,80,80+620*zoom}) {
            target:=gfx.Rectangle{target_x,source.y+source.height+38*zoom,280*zoom,98*zoom}
            for file in ([2]int{3,13}) {
                arrow:=package_arrow(source,target,card,file,zoom)
                local:=(arrow.origin-gfx.Vector2{source.x,source.y})/zoom
                testing.expect_value(t,package_file_at(card,e.Vec2(local)),card.files[file])
                testing.expect(t,arrow.shape.tip.y>target.y && arrow.shape.tip.y<target.y+target.height)
            }
        }
    }
}

@test
package_hover_highlights_all_importers_and_preserves_file_hover :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_project_path(t)
    a:=Editor{root=root,project=e.new_project(),view_mode=.Relationships,canvas={0,0,1280,760}}
    mem.dynamic_arena_init(&a.view_arena); defer mem.dynamic_arena_destroy(&a.view_arena)
    for dir in ([]string{"client","worker","common","other"}) {
        path:=e.join_path(root,dir)
        testing.expect(t,os.make_directory_all(path)==nil)
        source:=e.cat("package ",dir,"\n")
        if dir=="client" || dir=="worker" { source=e.cat(source,"import \"../common\"\n") }
        if dir=="client" || dir=="common" { source=e.cat(source,"import \"../other\"\n") }
        testing.expect(t,os.write_entire_file(e.join_path(path,"main.odin"),source)==nil)
    }
    for i in 0..<13 {
        name:=fmt.aprintf("part_%02d.odin",i)
        testing.expect(t,os.write_entire_file(e.join_path(root,"client",name),"package client\nimport \"../common\"\n")==nil)
    }
    catalog:=e.build_catalog(root,&a.project.config)
    a.catalog=&catalog
    open_relations(&a,.Import)
    g:=&a.view
    common,client,worker:^e.Node
    for &node in g.nodes {
        if node.name=="common" { common=&node }
        if node.name=="client" { client=&node }
        if node.name=="worker" { worker=&node }
    }
    if !testing.expect(t,common!=nil && client!=nil && worker!=nil && len(g.links)==4) { return }
    card:=&a.package_cards[common.id]
    if !testing.expect(t,len(card.importers)==15) { return }
    testing.expect(t,card.importers[0]=="client/main.odin" && card.importers[14]=="worker/main.odin")
    header:=world_to_screen(&a,g,common.position+e.Vec2{45,16})
    incoming:=package_hover(&a,g,header)
    testing.expect(t,incoming.id==common.id && incoming.file<0)
    testing.expect(t,scroll_package_importers(&a,g,header,-10) && card.importer_scroll==3)
    testing.expect(t,scroll_package_importers(&a,g,header,10) && card.importer_scroll==0)
    file:=world_to_screen(&a,g,client.position+e.Vec2{42,PACKAGE_FILES_TOP+12})
    outgoing:=package_hover(&a,g,file)
    testing.expect(t,outgoing.id==client.id && outgoing.file==0)
    testing.expect(t,!scroll_package_importers(&a,g,file,-1))
    for collapsed in ([2]bool{false,true}) {
        common.collapsed=collapsed; worker.collapsed=collapsed
        testing.expect_value(t,package_hover(&a,g,header),incoming)
        for hover in ([2]Package_Target{incoming,outgoing}) {
            highlighted,summaries:=0,0
            for link in g.links {
                from,to:=e.node_by_id(g,link.from_node),e.node_by_id(g,link.to_node)
                arrows:[dynamic]Package_Arrow
                collect_package_arrows(&a,g,from,to,link,a.package_cards[from.id],hover,&arrows)
                for arrow in arrows {
                    if arrow.layer==.Normal { testing.expect(t,arrow.color.a<255); continue }
                    highlighted+=1
                    if arrow.summary { summaries+=1 }
                    if hover==incoming { testing.expect(t,to==common && arrow.layer==.Incoming && arrow.color==RELATIONSHIP_COLORS[.Import]) }
                    else { testing.expect(t,from==client && arrow.layer==.Preview && arrow.color==RELATIONSHIP_COLORS[.Import]) }
                }
            }
            if hover==incoming { testing.expect(t,highlighted==15 && summaries==(1 if collapsed else 0)) }
            else { testing.expect(t,highlighted==2 && summaries==0) }
        }
    }
    // A pinned header keeps incoming imports blue and puts its outgoing arrows on top.
    a.drag_start=header
    package_card_click(&a,g,common,header,1)
    for collapsed in ([2]bool{false,true}) {
        common.collapsed=collapsed
        for link in g.links {
            from,to:=e.node_by_id(g,link.from_node),e.node_by_id(g,link.to_node)
            arrows:[dynamic]Package_Arrow
            collect_package_arrows(&a,g,from,to,link,a.package_cards[from.id],{},&arrows)
            testing.expect(t,len(arrows)>0)
            for arrow in arrows {
                if from==common {
                    testing.expect(t,arrow.layer==.Outgoing && arrow.color==OUTGOING_ARROW_COLOR && arrow.summary==collapsed)
                } else if to==common {
                    testing.expect(t,arrow.layer==.Incoming && arrow.color==RELATIONSHIP_COLORS[.Import])
                } else { testing.expect(t,arrow.layer==.Normal && arrow.color.a<255) }
            }
        }
    }
    a.drag_start=file
    package_card_click(&a,g,client,file,1)
    // Hover another row that shares a destination with the pinned file.
    other:=package_hover(&a,g,file+gfx.Vector2{0,PACKAGE_ROW_HEIGHT*g.zoom})
    testing.expect(t,other.id==client.id && other.file==1)
    for preview in ([3]Package_Target{other,outgoing,{}}) {
        yellow,blue:=0,0
        for link in g.links {
            from,to:=e.node_by_id(g,link.from_node),e.node_by_id(g,link.to_node)
            arrows:[dynamic]Package_Arrow
            collect_package_arrows(&a,g,from,to,link,a.package_cards[from.id],preview,&arrows)
            for arrow in arrows {
                switch arrow.layer {
                case .Outgoing:
                    testing.expect(t,from==client && arrow.color==OUTGOING_ARROW_COLOR)
                    yellow+=1
                case .Preview:
                    testing.expect(t,from==client && to==common && arrow.color==RELATIONSHIP_COLORS[.Import])
                    blue+=1
                case .Normal: testing.expect(t,arrow.color.a<255)
                case .Incoming: testing.expect(t,false)
                }
            }
        }
        testing.expect(t,yellow==2 && blue==(1 if preview==other else 0))
        testing.expect_value(t,a.pinned_imports,outgoing)
    }
    client.collapsed=true
    a.moving=true
    testing.expect(t,package_hover(&a,g,header).id==0)
    testing.expect_value(t,a.pinned_imports,outgoing)
    for link in g.links {
        from,to:=e.node_by_id(g,link.from_node),e.node_by_id(g,link.to_node)
        arrows:[dynamic]Package_Arrow
        collect_package_arrows(&a,g,from,to,link,a.package_cards[from.id],{},&arrows)
        testing.expect(t,len(arrows)==1 && arrows[0].summary && (arrows[0].layer==.Outgoing)==(from==client))
    }
    open_relations(&a,.Import)
    testing.expect(t,a.pinned_imports.id==0)
}

@test
package_map_omits_declaration_controls_and_frame :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/call_paths",ready=false)
    mem.dynamic_arena_init(&a.session_arena); defer mem.dynamic_arena_destroy(&a.session_arena)
    defer path_test_close(a); defer clear_editor_history(a)
    a.tabs.items[0].map_kind=.Packages
    a.project=e.new_project(); a.view_mode=.Relationships; a.group_by_file=true; a.relation_depth=1
    a.graph_workspace=a.canvas
    check_header :: proc(t:^testing.T,a:^Editor,packages:bool) {
        ui.begin(&a.ui)
        graph_header(a)
        ui.end(&a.ui)
        labels:=make(map[string]bool,context.temp_allocator)
        for command in a.ui.commands {
            if label,ok:=command.variant.(ui.Command_Text); ok { labels[label.str]=true }
        }
        for label in ([]string{"Group by file","Call paths","Depth 1"}) {
            testing.expectf(t,labels[label]==!packages,"Unexpected visibility for %s in %s",label,a.view.name)
        }
        testing.expect(t,labels["Show files"]==packages && !labels["Imports"])
        focused:=packages && a.relation_focus!=""
        testing.expect(t,labels["All packages"]==focused && labels["Back"]==!focused)
        testing.expect(t,labels["Fit all"] && labels["Fit node"])
    }
    open_relations(a,.Import)
    check_header(t,a,true)
    if !testing.expect(t,len(a.view.nodes)>0 && !a.relationship_files.active) { return }
    original:=a.view.nodes[0].position
    a.view.nodes[0].position={375,135}
    a.view.pan={16,72}
    e.store_layout(&a.project,fmt.aprintf("%s|file-frames",a.view_key),&a.view,relationships=true)
    a.viewing=false
    open_relations(a,.Import)
    testing.expect(t,a.view.nodes[0].position=={375,135} && a.view.pan=={16,72} && !a.relationship_files.active)
    reset_node_layout(a)
    testing.expect_value(t,a.view.nodes[0].position,original)
    open_relations(a,.Import,a.view.nodes[0].callee)
    check_header(t,a,true)
    testing.expect(t,!a.relationship_files.active)
    append(&a.catalog.relations,e.Relation{kind=.Import,from_key=a.view.nodes[0].callee,to_key="missing::package",unresolved=true})
    a.relationship_filters=e.ALL_RELATIONSHIP_CATEGORIES
    open_overview(a)
    testing.expect(t,.Import not_in active_relationship_filters(a))
    for node in a.view.nodes { testing.expect(t,node.type_name!="Package" && node.callee!="missing::package") }
    check_header(t,a,false)
    testing.expect(t,a.group_by_file && a.relationship_files.active)
}

when ODIN_TEST {
    click_package_control :: proc(t:^testing.T,a:^Editor,name:string) {
        frame :: proc(a:^Editor) { ui.begin(&a.ui); graph_header(a); ui.end(&a.ui) }
        frame(a)
        for cmd in a.ui.commands {
            label,ok:=cmd.variant.(ui.Command_Text)
            if !ok || label.str!=name { continue }
            x,y:=label.pos.x+3,label.pos.y+5
            ui.input_mouse_move(&a.ui,x,y); frame(a)
            ui.input_mouse_down(&a.ui,x,y,.LEFT); ui.input_mouse_up(&a.ui,x,y,.LEFT); frame(a)
            return
        }
        testing.expectf(t,false,"Missing package control %s",name)
    }

    @test
    all_packages_restores_disconnected_cards_and_fits_saved_layout :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        other:=e.join_path(root,"other")
        testing.expect(t,os.make_directory_all(other)==nil)
        testing.expect(t,os.write_entire_file(e.join_path(other,"data.odin"),"package other\n")==nil)
        a:=layout_test_open(t,home,root); defer switch_test_close(a)
        project_map_tab(a,.Packages)
        a.graph_workspace=a.canvas
        for action in 0..<3 {
            compact:=action!=0
            set_package_compact(a,compact)
            if !testing.expect(t,len(a.view.nodes)==2) { return }
            a.view.nodes[1].position={1700,900}
            a.view.pan={-3000,2000}; a.view.zoom=2
            node:=&a.view.nodes[0]; a.selected=node.id
            if compact { enter_selected(a,&a.view,false) }
            else {
                a.drag_start=world_to_screen(a,&a.view,node.position+e.Vec2{42,15})
                package_card_click(a,&a.view,node,a.drag_start,1)
                package_card_click(a,&a.view,node,a.drag_start,2)
            }
            if !testing.expect(t,a.relation_focus!="" && len(a.view.nodes)==1) { return }
            if action==0 { click_package_control(t,a,"All packages") }
            else if action==1 { go_parent(a) }
            else { project_map_tab(a,.Packages) }
            if !testing.expect(t,a.relation_focus=="" && len(a.view.nodes)==2 && a.compact_packages==compact) { return }
            testing.expect(t,a.selected==0 && a.pinned_imports=={})
            testing.expect(t,a.view.nodes[1].position=={1700,900})
            for &card in a.view.nodes {
                r:=node_rect(a,&a.view,&card)
                testing.expect(t,r.x>=0 && r.y>=0 && r.x+r.width<=a.canvas.width && r.y+r.height<=a.canvas.height)
            }
        }
    }

    @test
    compact_packages_restore_layout_and_inline_expansion :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena
        mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        for dir in ([]string{"route","storage","other"}) {
            path:=e.join_path(root,dir)
            testing.expect(t,os.make_directory_all(path)==nil)
            testing.expect(t,os.write_entire_file(e.join_path(path,"data.odin"),e.cat("package ",dir,"\n"))==nil)
        }
        for file in ([]string{"app.odin","dispatch.odin"}) {
            testing.expect(t,os.write_entire_file(e.join_path(root,file),"package sample\nimport \"route\"\n")==nil)
        }
        a:=layout_test_open(t,home,root); defer switch_test_close(a)
        testing.expect(t,a.compact_packages)
        set_package_compact(a,false) // A new map starts compact even from an expanded tab.
        project_map_tab(a,.Packages)
        a.graph_workspace=a.canvas
        if !testing.expect(t,a.compact_packages && len(a.view.links)==1 && len(a.view.nodes)==4) { return }
        link:=a.view.links[0]
        from,to:=e.node_by_id(&a.view,link.from_node),e.node_by_id(&a.view,link.to_node)
        for node in a.view.nodes { testing.expect(t,node.collapsed) }
        // The previous compact grid used 230 x 34 headers on a 290 x 72 pitch.
        original:=a.view.nodes[3].position
        for &node,i in a.view.nodes { node.position={f32(i%2)*290,f32(i/2)*72} }
        a.view.nodes[3].position+=e.Vec2{8,9}
        e.store_layout(&a.project,strings.trim_suffix(a.view_key,"-v2"),&a.view,relationships=true)
        testing.expect(t,restore_package_layout(a))
        testing.expect(t,a.view.nodes[3].position==original+e.Vec2{8,9})
        testing.expect(t,!gfx.overlaps(node_rect(a,&a.view,&a.view.nodes[1]),node_rect(a,&a.view,&a.view.nodes[3])))
        testing.expect_value(t,package_directory_label(from),"Project root")
        testing.expect_value(t,package_directory_label(to),"route")
        card:=a.package_cards[from.id]
        testing.expect_value(t,package_file_count(card),"3 files")
        arrows:[dynamic]Package_Arrow
        collect_package_arrows(a,&a.view,from,to,link,card,{to.id,-1},&arrows)
        testing.expect(t,len(arrows)==1 && arrows[0].summary && arrows[0].layer==.Incoming)
        double_click :: proc(a:^Editor,node:^e.Node) {
            point:=e.Vec2{42,70} if node.collapsed else e.Vec2{42,15}
            a.drag_start=world_to_screen(a,&a.view,node.position+point)
            package_card_click(a,&a.view,node,a.drag_start,1)
            package_card_click(a,&a.view,node,a.drag_start,2)
        }
        compact_key:=a.view_key
        click_package_control(t,a,"Show files")
        if !testing.expect(t,!a.compact_packages && a.view_key!=compact_key && a.persistence.workspace_dirty) { return }
        expanded_key:=a.view_key
        from.position={193,241}; a.view.pan={12,34}; a.view.zoom=.75
        click_package_control(t,a,"Show files")
        if !testing.expect(t,a.compact_packages && a.view_key==compact_key) { return }
        before:=from.position
        double_click(a,from)
        testing.expect(t,!from.collapsed && a.pinned_imports=={} && from.position==before && a.relation_focus=="")
        for &other in a.view.nodes {
            if other.id!=from.id { testing.expect(t,other.collapsed && !gfx.overlaps(node_rect(a,&a.view,from),node_rect(a,&a.view,&other))) }
        }
        clear(&arrows)
        collect_package_arrows(a,&a.view,from,to,link,card,{to.id,-1},&arrows)
        testing.expect(t,len(arrows)==2 && !arrows[0].summary && !arrows[1].summary)
        double_click(a,from)
        testing.expect(t,from.collapsed && from.position==before)
        double_click(a,from)
        from.position={21,48}; a.view.pan={91,87}; a.view.zoom=.92
        click_package_control(t,a,"Show files")
        testing.expect(t,!a.compact_packages && a.view_key==expanded_key && from.position=={193,241} && a.view.pan=={12,34} && a.view.zoom==.75)
        click_package_control(t,a,"Show files")
        testing.expect(t,a.compact_packages && a.view_key==compact_key && from.position=={21,48} && a.view.pan=={91,87} && a.view.zoom==.92)
        testing.expect_value(t,save_editor_on_leave(a),"")
        b:=layout_test_open(t,home,root); defer switch_test_close(b)
        if !testing.expect(t,b.compact_packages && b.view_key==compact_key && len(b.view.links)==1) { return }
        restored:=e.node_by_id(&b.view,b.view.links[0].from_node)
        testing.expect(t,!restored.collapsed && restored.position=={21,48} && b.view.pan=={91,87} && b.view.zoom==.92)
        testing.expect(t,e.node_by_id(&b.view,b.view.links[0].to_node).collapsed)
        set_package_compact(b,false)
        testing.expect(t,restored.position=={193,241} && b.view.pan=={12,34} && b.view.zoom==.75)
        testing.expect_value(t,save_editor_on_leave(b),"")
        c:=layout_test_open(t,home,root); defer switch_test_close(c)
        project_map_tab(c,.Packages)
        testing.expect(t,!c.compact_packages && c.view_key==expanded_key)
        for node in c.view.nodes { testing.expect(t,!node.collapsed) }
    }
}
