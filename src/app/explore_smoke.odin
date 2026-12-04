package main

import "core:fmt"
import "core:os"
import "core:strings"
import e "../engine"
import gfx "../desktop"
import ui "../ui"

// Run on a disposable source project so the smoke can save its metadata.
exploration_smoke_frame:int=-1
exploration_smoke_key:string
exploration_smoke_node:e.Id
exploration_smoke_before:int
exploration_smoke_capture:string

exploration_capture :: proc(a:^Editor,name:string) {
    path:=e.join_path(e.metadata_dir(a.root),name)
    smoke_expect(validate_diagnostic_output(path,a.root)=="","Exploration screenshot is inside the test project")
    exploration_smoke_capture=strings.clone(path)
}

exploration_smoke_input :: proc(a:^Editor,frame:int) {
    if a.catalog==nil { return }
    if exploration_smoke_frame<0 {
        if !request_project_syntax(a) { return }
        exploration_smoke_frame=frame
    }
    // Desktop event polling can restore the physical cursor between frames.
    // Replay its injected position through the press/release sequence.
    smoke_mouse(smoke_pointer)
    offset:=frame-exploration_smoke_frame
    if offset==3 && a.pending_catalog_root!="" {
        exploration_smoke_frame+=1
        return
    }
    switch offset {
    case 2:
        smoke_expect(a.explore_only && a.root!="","Read-only exploration has a project folder")
        smoke_expect(a.view_mode==.VisualCode && a.viewing && a.view.read_only && strings.has_prefix(a.view_key,"procedure-root:"),"Startup opens the separate Visual Code view")
        smoke_expect(len(a.view.nodes)==1 && len(a.view.links)==0 && a.view.nodes[0].name=="main","Default Visual Code view contains only main, without relationship neighbors")
        smoke_expect(a.catalog.file_count>0 && len(a.catalog.entries)>0,"External Odin sources indexed")
        main_menu_run(a,.Save)
        smoke_expect(!a.dirty && a.pending_catalog_root==a.root,"Save writes the layout and queues the source catalog")
        exploration_capture(a,"procedure-root.png")
        for entry in a.catalog.entries {
            if entry.kind==.Procedure && entry.active && entry.body!=nil && entry.project_source && !entry.test_file {
                if exploration_smoke_key=="" { exploration_smoke_key=strings.clone(entry.key) }
            }
        }
        smoke_expect(exploration_smoke_key!="","Found a source procedure for navigation")
    case 3:
        smoke_expect(os.exists(e.join_path(e.metadata_dir(a.root),"catalog.json")),"Save publishes the source catalog into the workspace")
        switch_view_mode(a,.Relationships)
        open_overview(a,exploration_smoke_key)
        if !PROJECT_AUTHORING_ENABLED { smoke_hover_menu_command(a,.File,"Project mode: Read-only") }
    case 4:
        if !PROJECT_AUTHORING_ENABLED { smoke_hover_menu_command(a,.File,"Project mode: Read-only") }
    case 5:
        if !PROJECT_AUTHORING_ENABLED {
            greyed,first_line,second_line:=false,false,false
            for command in a.ui.commands {
                label,ok:=command.variant.(ui.Command_Text)
                if !ok { continue }
                switch label.str {
                case "Project mode: Read-only": greyed=label.color==a.ui.style.colors[.DISABLED_TEXT]
                case PROJECT_AUTHORING_DISABLED_LINE_1: first_line=true
                case PROJECT_AUTHORING_DISABLED_LINE_2: second_line=true
                }
            }
            smoke_expect(greyed && first_line && second_line,"The disabled File menu control displays its tooltip on hover")
            exploration_capture(a,"project-mode-tooltip.png")
            smoke_button(.LEFT,true); smoke_button(.LEFT,false)
        }
    case 6:
        if !PROJECT_AUTHORING_ENABLED {
            smoke_expect(a.explore_only && a.popup==.MainMenu,"Clicking the disabled project mode leaves the menu open and access unchanged")
            close_popup(a)
        }
        smoke_expect(a.view_mode==.Relationships && a.viewing && a.view.read_only && a.relation_overview,"Relationship neighborhood is read-only and stays in Relationships mode")
        for n in a.view.nodes { if n.callee==exploration_smoke_key { exploration_smoke_node=n.id; break } }
        smoke_expect(exploration_smoke_node!=0,"Focused declaration remains on the graph")
        a.selected=exploration_smoke_node; a.selection[exploration_smoke_node]=true; frame_graph(a,true)
    case 8:
        n:=e.node_by_id(&a.view,exploration_smoke_node); r:=node_rect(a,&a.view,n)
        smoke_mouse({r.x+min(r.width-10,30),r.y+12}); smoke_button(.LEFT,true)
    case 9: smoke_button(.LEFT,false)
    case 11:
        smoke_expect(a.entry_key==exploration_smoke_key && a.selected==exploration_smoke_node,"Graph click selects the source declaration in the inspector")
        frame_graph(a,false); exploration_capture(a,"procedure-data.png")
    case 12: frame_relationship_view(a,exploration_smoke_key); open_relations(a,.Call,exploration_smoke_key)
    case 15:
        smoke_expect(a.view_mode==.Relationships && a.viewing && a.view.read_only && !a.relation_overview && a.relation_kind==.Call,"Calls relationship view opens without Visual Code")
        exploration_capture(a,"calls.png")
    case 16:
        switch_view_mode(a,.VisualCode)
        open_body(a,e.catalog_entry(a.catalog,exploration_smoke_key))
    case 19:
        smoke_expect(a.view_mode==.VisualCode && a.viewing && a.view.read_only && strings.has_prefix(a.view_key,"body:"),"Procedure statement graph opens in Visual Code mode")
        smoke_expect(len(a.view.nodes)>1,"Procedure body contains source statements")
        for n in a.view.nodes { if n.source.file!="" { a.selected=n.id; a.selection[n.id]=true; open_source(a,n.source); frame_graph(a,true); break } }
        smoke_expect(a.source_location.file!="" && a.source_text!="","Original statement source is available")
        exploration_capture(a,"body.png")
        exploration_smoke_before=len(a.project.graphs)
        smoke_expect(!generate_project(a,true),"Generate is blocked during source exploration")
        start_compiler(a,.Build,true)
        smoke_expect(a.process_job==nil && len(a.project.graphs)==exploration_smoke_before,"Build/run cannot mutate or execute the explored project")
    case 23:
        switch_view_mode(a,.Relationships)
        for entry in a.catalog.entries { if entry.project_source && entry.kind==.Type && entry.active { open_overview(a,entry.key); break } }
        smoke_expect(a.relation_overview,"Data type neighborhood opens")
        exploration_capture(a,"data-type.png")
    case 26:
        smoke_expect(save_editor(a)=="","Layouts save into the local workspace")
        saved,err:=e.load_project(a.root)
        smoke_expect(err=="" && saved.exploration_source=="." && len(saved.layouts)>0,"Workspace retains source reference and layouts")
        refresh_index(a)
        smoke_expect(a.index_job!=nil && a.index_job.root==a.root,"Refresh still parses the original read-only source")
    }
}

exploration_smoke_verify :: proc(a:^Editor,frame:int) -> bool {
    if exploration_smoke_capture!="" {
        smoke_expect(capture_editor(a,exploration_smoke_capture),"Exploration screenshot saved successfully")
        exploration_smoke_capture=""
    }
    if exploration_smoke_frame<0 || frame-exploration_smoke_frame<30 || a.catalog==nil || !catalog_explorer_smoke_done { return false }
    smoke_expect(a.explore_only && a.viewing && a.view.read_only,"Refreshed source reopens its read-only overview")
    switch_view_mode(a,.Relationships)
    for &entry in a.catalog.entries { if entry.kind==.Package && entry.project_source && entry.package_name!="" {
        open_declaration(a,&entry)
        smoke_expect(text_get(&a.filter_package)==entry.package_name && a.relation_kind==.Import,"Package drill-down filters declarations and shows imports")
        break
    } }
    text_set(&a.filter_package,""); open_relations(a,.Import)
    smoke_expect(save_editor(a)=="","Refreshed layouts save to local workspace")
    fmt.printf("Exploration smoke passed: %d Odin files, %d declarations, %d relationships; separate Visual Code/relationship modes, package/procedure/data/body navigation, graph selection, export, layout save/reload, generation/build/run blocked, refresh. Project: %s.\n",a.catalog.file_count,len(a.catalog.entries),len(a.catalog.relations),a.root)
    return true
}
