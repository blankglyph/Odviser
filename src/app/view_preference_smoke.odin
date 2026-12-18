package main

import "core:fmt"
import "core:os"
import "core:strings"
import e "../engine"
import ui "../ui"
import gfx "../desktop"

View_Preference_Smoke :: struct {
    main,helper,record,constant,global:^e.Catalog_Entry,
    file_key,directory_key:string,
    authored,store,source_store,relationship_procedure:e.Id,
    relationship_pan:e.Vec2,
    relationship_zoom:f32,
    fallback_key:string,
    frame:int,
    done:bool,
}
view_preference_smoke_state:View_Preference_Smoke

view_preference_smoke_hover_entry :: proc(a:^Editor,entry:^e.Catalog_Entry) {
    rows:=catalog_explorer_smoke_rows(a)
    for row,index in rows {
        if row.kind!=.Declaration || row.entry_index!=catalog_entry_index(a,entry) { continue }
        catalog_explorer_smoke_reveal(a,index)
        smoke_mouse(catalog_explorer_smoke_position(a,row,index,false)); return
    }
    smoke_expect(false,fmt.tprintf("Preference explorer declaration is visible: %s",entry.name))
}

view_preference_smoke_hover_row :: proc(a:^Editor,key:string,disclosure:bool) {
    row,index,ok:=catalog_explorer_smoke_row(a,key)
    smoke_expect(ok,"Preference explorer container is visible")
    catalog_explorer_smoke_reveal(a,index)
    catalog_explorer_smoke_hover(a,key,disclosure)
}

view_preference_smoke_expect_fallback :: proc(a:^Editor,preferred:View_Mode) {
    smoke_expect(a.view_mode==.Relationships && relation_view(a),"Inapplicable source selection displays only Relationships")
    smoke_expect(!visual_code_view_available(a),"Visual Code is unavailable for a nonprocedure selection")
    smoke_expect(a.preferred_view_mode==preferred,"Automatic fallback preserves the explicit view preference")
 disabled_visible:bool
    for command in a.ui.commands {
        text,ok:=command.variant.(ui.Command_Text)
        if !ok || text.str!="Visual Code" { continue }
        disabled_visible=true
        smoke_expect(text.color!=a.ui.style.colors[.TEXT],"Unavailable procedure radio is drawn with muted text")
    }
    smoke_expect(disabled_visible,"Unavailable procedure radio remains visible")
}

view_preference_smoke_expect_container :: proc(a:^Editor,kind:Catalog_Tree_Kind,preferred:View_Mode) {
    selection:=current_view_selection(a)
    smoke_expect(a.view_mode==.Source && selection.kind==.Container && selection.container_kind==kind,"Explorer containers open in Source")
    smoke_expect(a.preferred_view_mode==preferred && !relationships_view_available(a) && !visual_code_view_available(a),"Container selection disables both graph views and retains the preferred mode")
    visible:=0
    header:=ui.get_container(&a.ui,"Graph tabs")
    for command in a.ui.commands {
        text,ok:=command.variant.(ui.Command_Text)
        if !ok || !ui.contains(header.rect,text.pos) { continue }
        if kind==.Directory { smoke_expect(text.str!="Source","The folder header omits the Source radio") }
        if text.str!="Relationships" && text.str!="Visual Code" { continue }
        smoke_expect(text.color!=a.ui.style.colors[.TEXT],"Disabled graph radio has muted text")
        visible+=1
    }
    smoke_expect(visible==(2 if kind==.File else 0),"Only files show disabled graph radios")
    if kind==.File { smoke_expect(a.source_view_content.whole_file && same_path(a.source_view_content.file,selection.path),"The selected file opens in full") }
    else { smoke_expect(!a.source_view_content.available,"Selecting a folder clears the previous source text") }
}

view_preference_smoke_expect_procedure :: proc(a:^Editor,entry:^e.Catalog_Entry,mode:View_Mode) {
    smoke_expect(a.view_mode==mode && visual_code_view_available(a) && relationships_view_available(a),"Procedure selection enables both graph views and restores the remembered mode")
    selected:=selected_catalog_entry(a)
    smoke_expect(selected==entry,"Selected source procedure retains its exact declaration identity")
    if mode==.VisualCode {
        smoke_expect(strings.has_prefix(a.view_key,"body:") && a.body_entry_key==entry.key && a.body_source==entry.source && a.scope==a.view.root_scope,
            "Selecting a procedure opens its implementation at its outermost scope")
    } else { smoke_expect(relation_view(a),"Relationship preference never opens procedure nodes") }
}

view_preference_smoke_hover_related_main :: proc(a:^Editor) {
 inspector:=ui.get_container(&a.ui,"Inspector")
    for command in a.ui.commands {
        text,ok:=command.variant.(ui.Command_Text)
        if !ok || !strings.has_suffix(text.str," / main") { continue }
        if text.pos[0]<inspector.body.x || text.pos[0]>=inspector.body.x+inspector.body.w || text.pos[1]<inspector.body.y || text.pos[1]>=inspector.body.y+inspector.body.h { continue }
        smoke_mouse({f32(text.pos[0])+8,f32(text.pos[1])+8}); return
    }
    smoke_expect(false,"Inspector presents main as a related declaration")
}

view_preference_smoke_input :: proc(a:^Editor,elapsed:int) {
    frame:=elapsed
    if elapsed>=39 && elapsed<53 {
        smoke_mouse(smoke_pointer)
        switch elapsed {
        case 48: smoke_hover_graph_header(a,"Group by file")
        case 49: smoke_button(.LEFT,true)
        case 45,50: smoke_button(.LEFT,false)
        case 42:
            smoke_expect(len(a.relationship_files.frames)>0,"The default file grouping opened a frame")
            r:=file_frame_rect(a,&a.view,&a.relationship_files.frames[0])
            smoke_mouse({r.x+r.width/2,r.y+12*a.view.zoom})
        case 43: smoke_button(.LEFT,true)
        case 44: smoke_mouse(smoke_pointer+{18,12})
        }
        return
    }
    if elapsed>=53 { frame-=14 }
    s:=&view_preference_smoke_state; if s.done { return }
    s.frame=frame
    if frame>0 { smoke_mouse(smoke_pointer) }
    // This phase returns to the Relationships snapshot captured by a native
    // procedure-card click. Its visible card and catalog identity must agree.
    if frame>=107 && frame<119 {
        switch frame {
        case 107,108: smoke_hover_view_radio(a,.Relationships)
        case 109,115: smoke_button(.LEFT,true)
        case 110,116: smoke_button(.LEFT,false)
        case 113,114: smoke_hover_view_radio(a,.VisualCode)
        }
        return
    }
    // A real project switch clears view snapshots while retaining the user's
    // Relationships choice. Its existing authored graph must remain reachable.
    if frame>=149 && frame<169 {
        switch frame {
        case 149,150: smoke_hover_view_radio(a,.Relationships)
        case 151,159: smoke_button(.LEFT,true)
        case 152,160: smoke_button(.LEFT,false)
        case 155:
            project_root:=e.join_path(a.root,"reopened-authored")
            smoke_expect(os.make_directory_all(project_root)==nil,"Reopened authored project stays local")
            smoke_expect(e.save_project(project_root,&a.project)=="","Reopen fixture preserves the existing authored graph")
            smoke_expect(open_project_directory(a,project_root),"Switch to a fresh saved authored project")
        case 157,158: smoke_hover_view_radio(a,.VisualCode)
        }
        return
    }
    scenario_frame:=frame
    if frame>=119 { scenario_frame-=12 }
    if frame>=169 { scenario_frame-=20 }
    switch scenario_frame {
    case 0:
        // The opt-in test owns a fresh local project. This fixture has no
        // imports and cannot generate anything inside an external source tree.
        declarations:="package preference_fixture\nRecord :: struct { value: i32 }\nLIMIT :: 7\nstate: i32\n"
        smoke_expect(os.write_entire_file(e.join_path(a.root,"types.odin"),declarations)==nil,"Write the second file for the relationship frame fixture")
        source:="package preference_fixture\nhelper :: proc(record: Record) -> i32 { return record.value + LIMIT + state }\nmain :: proc() { record: Record; value := helper(record); _ = value }\n"
        smoke_expect(os.write_entire_file(e.join_path(a.root,"main.odin"),source)==nil,"Preference source fixture stays in the fresh local smoke project")
        e.destroy_job(a.index_job); a.index_job=nil
        a.catalog=new(e.Catalog); a.catalog^=e.build_catalog(a.root,&a.project.config)
        for &entry in a.catalog.entries {
            switch entry.name {
            case "main": s.main=&entry
            case "helper": s.helper=&entry
            case "Record": s.record=&entry
            case "LIMIT": s.constant=&entry
            case "state": s.global=&entry
            }
        }
        smoke_expect(s.main!=nil && s.helper!=nil && s.record!=nil && s.constant!=nil && s.global!=nil,"Preference fixture indexes procedures, type, constant and global")
        a.explore_only=true; a.include_dependencies=false; a.popup=.None
        text_set(&a.query,""); text_set(&a.filter_package,""); text_set(&a.filter_tag,""); a.hidden_catalog_kinds={}; a.favorite_only=false
        matches:=catalog_matches(a); rows:=build_catalog_tree(a,matches[:],a.catalog_expanded.states,true)
        for row in rows {
            if row.kind==.Directory || row.kind==.File { set_catalog_tree_expansion(&a.catalog_expanded,row.key,true) }
            if row.kind==.Directory { s.directory_key=strings.clone(row.key) }
            if row.kind==.File && same_path(row.source_file,s.main.source.file) { s.file_key=strings.clone(row.key) }
        }
    case 1:
        switch_view_mode(a,.VisualCode); select_catalog_declaration(a,s.main)
    case 3,4,21,22: view_preference_smoke_hover_entry(a,s.record)
    case 9,10,51,52: smoke_hover_view_radio(a,.VisualCode)
    case 15,16,33,34,57,58,75,76,123,124: view_preference_smoke_hover_entry(a,s.main)
    case 27,28: smoke_hover_view_radio(a,.Relationships)
    case 39,40: view_preference_smoke_hover_entry(a,s.constant)
    case 45,46,93,94: view_preference_smoke_hover_entry(a,s.helper)
    case 5,17,23,35,41,47,59,65,77,83,95,125: smoke_open_explorer_row()
    case 11,29,53,71,89,103,110,117,132: smoke_button(.LEFT,true)
    case 37,43:
        arrow:=ui.Icon.ARROW_RIGHT if scenario_frame==37 else ui.Icon.ARROW_LEFT
        for command in a.ui.commands {
            icon,ok:=command.variant.(ui.Command_Icon)
            if !ok || icon.id!=arrow { continue }
            r:=icon.rect
            smoke_mouse({f32(r.x+r.w/2),f32(r.y+r.h/2)}); smoke_button(.LEFT,true)
            break
        }
    case 6,12,18,24,30,36,38,42,44,48,54,60,66,72,78,84,90,96,104,111,118,126,133: smoke_button(.LEFT,false)
    case 8:
        s.fallback_key=strings.clone(a.view_key)
        sidebar_smoke_capture(a,"type-flow.png")
    case 20: sidebar_smoke_capture(a,"procedure-restored.png")
    case 49:
        g:=current_graph(a)
        s.relationship_pan,s.relationship_zoom=g.pan,g.zoom
        for &node in g.nodes { node.position+=e.Vec2{415,-260} }
        g.pan+=e.Vec2{350,120}; g.zoom=0.1
        reload_relationship_view(a)
        smoke_expect(a.view.zoom==0.1,"Reopening the neighborhood restores its saved custom camera")
        smoke_hover_graph_header(a,"Reset layout"); smoke_button(.LEFT,true)
    case 50:
        smoke_button(.LEFT,false); sidebar_smoke_capture(a,"relationship-arrows.png")
    case 63,64: view_preference_smoke_hover_row(a,s.file_key,false)
    case 67: smoke_hover_view_radio(a,.Relationships); smoke_button(.LEFT,true)
    case 68: smoke_button(.LEFT,false)
    case 69,70: view_preference_smoke_hover_row(a,s.file_key,true)
    case 81: switch_view_mode(a,.Relationships)
    case 82: view_preference_smoke_hover_row(a,s.directory_key,false)
    case 87,88: view_preference_smoke_hover_row(a,s.directory_key,true)
    case 99:
        switch_view_mode(a,.Relationships); select_catalog_declaration(a,s.record); focus_declaration(a,s.record); a.preferred_view_mode=.VisualCode
        g:=current_graph(a)
        for &node in g.nodes { if node.callee==s.main.key { s.relationship_procedure=node.id; a.selected=node.id; clear(&a.selection); a.selection[node.id]=true; frame_graph(a,true); break } }
        smoke_expect(s.relationship_procedure!=0,"Type relationship graph contains a related procedure card")
        a.selected=0; clear(&a.selection); a.ui.focus_id=0
    case 101,102:
        g:=current_graph(a); n:=e.node_by_id(g,s.relationship_procedure); r:=node_rect(a,g,n)
        smoke_mouse({r.x+min(f32(30),r.width-10),r.y+12})
    case 107: switch_view_mode(a,.Relationships); select_catalog_declaration(a,s.record); focus_declaration(a,s.record); a.preferred_view_mode=.VisualCode
    case 108,109: view_preference_smoke_hover_related_main(a)
    case 114:
        open_body(a,s.main)
        g:=current_graph(a)
        for &node in g.nodes { if node.kind==.Variable && node.name=="value" { s.source_store=node.id; a.selected=node.id; clear(&a.selection); a.selection[node.id]=true; frame_graph(a,true); break } }
        smoke_expect(s.source_store!=0,"Source procedure body contains a Store card")
        a.selected=0; clear(&a.selection); a.ui.focus_id=0
    case 115,116:
        g:=current_graph(a); node:=e.node_by_id(g,s.source_store)
        if e.folded_store_owner(g,s.source_store)!=0 {
            r:=folded_store_rect(a,g,node); smoke_mouse({r.x+8*g.zoom,r.y+r.height/2})
        } else { r:=node_rect(a,g,node); smoke_mouse({r.x+20,r.y+12}) }
    case 121:
        select_catalog_declaration(a,s.global); focus_declaration(a,s.global)
    case 129:
        a.explore_only=false; a.ui.focus_id=0
        s.authored=e.create_graph(&a.project,"authored",".","preference_fixture"); open_graph(a,s.authored)
        g:=current_graph(a); s.store=e.create_node(&a.project,g,.Variable,g.root_scope,{-120,-60},"i32")
        a.selected=s.store; clear(&a.selection); a.selection[s.store]=true; frame_graph(a,true)
    case 130,131:
        g:=current_graph(a); r:=node_rect(a,g,e.node_by_id(g,s.store)); smoke_mouse({r.x+20,r.y+12})
    case 139:
        // Exercise source-only startup without an available procedure. The
        // temporary catalog lives under this test project as well.
        source_root:=e.join_path(a.root,"nonprocedures")
        smoke_expect(os.make_directory_all(source_root)==nil,"Nonprocedure startup fixture stays local")
        smoke_expect(os.write_entire_file(e.join_path(source_root,"types.odin"),"package types_only\nOnly_Type :: struct {}\nOther_Type :: struct {}\nONLY_CONSTANT :: 3\n")==nil,"Nonprocedure startup source stays local")
        a.catalog=new(e.Catalog); a.catalog^=e.build_catalog(source_root,&a.project.config)
        a.explore_only=true; a.view_mode=.VisualCode; a.visual_code_root_key=""; a.visual_code_root_source={}; a.body_entry_key=""; a.body_source={}
        set_catalog_selected_entry(a,nil)
        smoke_expect(default_visual_code_entry(a)!=nil && default_visual_code_entry(a).kind==.Type,"A types-only source project has an applicable definition view")
        open_procedure_root(a)
    case 143,144:
        if scenario_frame==143 { a.view.pan={137,-91}; a.view.zoom=.79 }
        smoke_hover_menu_command(a,.View,"Project packages")
    case 145,162,167,179: smoke_button(.LEFT,true)
    case 146,163,168,180: smoke_button(.LEFT,false)
    case 152:
        point:=gfx.Vector2{a.canvas.x+20,a.canvas.y+20}
        smoke_expect(node_at(a,current_graph(a),point)==0,"The package map test clicks empty canvas space")
        smoke_mouse(point); smoke_button(.LEFT,true); smoke_button(.LEFT,false)
    case 160,161: smoke_hover_menu_command(a,.View,"Project overview")
    case 164: switch_view_mode(a,.Source)
    case 165,166: smoke_hover_view_radio(a,.Relationships)
    case 170:
        select_catalog_container(a,.Directory,a.root)
        main_menu_run(a,.ProjectOverview)
    case 172: smoke_hover_graph_header(a,"Data"); smoke_button(.LEFT,true)
    case 173: smoke_button(.LEFT,false)
    case 177,178: smoke_hover_graph_header(a,"Uncertain")
    case 182: main_menu_run(a,.ProjectPackages)
    case 184: main_menu_run(a,.ProjectOverview)
    case 186: a.tabs.request={kind=.Select,index=0}
    }
}

view_preference_smoke_verify :: proc(a:^Editor,elapsed:int) -> bool {
    frame:=elapsed
    if elapsed>=39 && elapsed<53 {
        if elapsed==42 {
            header:=ui.get_container(&a.ui,"Graph tabs")
            checked:=false
            for command in a.ui.commands {
                if icon,ok:=command.variant.(ui.Command_Icon); ok && icon.id==.CHECK && ui.contains(header.rect,{icon.rect.x,icon.rect.y}) {
                    checked=true; break
                }
            }
            smoke_expect(checked && a.group_by_file && a.relationship_files.active,"Group by file is checked and applied when Relationships first opens")
            smoke_expect(len(a.relationship_files.frames)==2 && len(a.view.nodes)==5 && len(a.view.links)>0,"The default layout frames both source files in the selected neighborhood")
            sidebar_smoke_capture(a,"relationship-file-frames.png")
        } else if elapsed==46 {
            for file,i in a.relationship_files.frames {
                for index in file.members {
                    delta:=(a.view.nodes[index].position-a.relationship_files.positions[index])*a.view.zoom
                    desired:=e.Vec2{18,12} if i==0 else e.Vec2{}
                    smoke_expect(abs(delta.x-desired.x)<1 && abs(delta.y-desired.y)<1,"Dragging a file header moves exactly its members")
                }
            }
        } else if elapsed==51 {
            smoke_expect(!a.group_by_file && !a.relationship_files.active,"The Relationships checkbox restores the ungrouped view")
        }
        return false
    }
    if elapsed>=53 { frame-=14 }
    s:=&view_preference_smoke_state
    if frame>=107 && frame<119 {
        switch frame {
        case 112:
            view_preference_smoke_expect_procedure(a,s.main,.Relationships)
            g:=current_graph(a); selected:=e.node_by_id(g,a.selected)
            smoke_expect(selected!=nil && selected.callee==s.main.key && a.preferred_view_mode==.Relationships,"Restored relationship procedure card agrees with its Inspector identity and enabled Procedure radio")
        case 118: view_preference_smoke_expect_procedure(a,s.main,.VisualCode)
        }
        return false
    }
    if frame>=149 && frame<169 {
        switch frame {
        case 154:
            smoke_expect(a.view_mode==.Relationships && a.preferred_view_mode==.Relationships,"Explicit radio retains Relationships before opening another authored project")
        case 158:
            smoke_expect(a.view_mode==.VisualCode && a.preferred_view_mode==.VisualCode && !a.mode_views[int(View_Mode.VisualCode)].valid && selected_catalog_entry(a)==nil,"A fresh project starts in Visual Code without the previous project's mode, snapshots or selection")
            smoke_expect(e.graph_by_id(&a.project,a.active_graph)!=nil && visual_code_view_available(a),"An existing authored graph enables Visual Code even before a mode snapshot exists")
        case 162:
            g:=current_graph(a)
            smoke_expect(a.view_mode==.VisualCode && !a.viewing && g!=nil && g.id==s.authored,"Native Procedure radio opens the saved authored graph after a project switch")
        }
        return false
    }
    scenario_frame:=frame
    if frame>=119 { scenario_frame-=12 }
    if frame>=169 { scenario_frame-=20 }
    switch scenario_frame {
    case 2: view_preference_smoke_expect_procedure(a,s.main,.VisualCode)
    case 8,26:
        smoke_expect(type_root_view(a) && visual_code_view_available(a) && selected_catalog_entry(a)==s.record && a.preferred_view_mode==.VisualCode,"Types stay in Visual Code without falling back to Relationships")
    case 14:
        smoke_expect(type_root_view(a) && a.view_key==s.fallback_key && selected_catalog_entry(a)==s.record,"Clicking the current Visual Code control retains the type selection")
    case 20,62,80,106,113: view_preference_smoke_expect_procedure(a,s.main,.VisualCode)
    case 32:
        smoke_expect(a.view_mode==.Relationships && visual_code_view_available(a) && a.preferred_view_mode==.Relationships,"An explicit Relationships choice is respected for types")
    case 38:
        view_preference_smoke_expect_procedure(a,s.main,.Relationships)
        smoke_expect(a.relation_depth==2 && a.relation_focus==s.main.key && len(a.view.nodes)==5,"Right depth arrow adds helper's dependencies to main's neighborhood")
    case 44:
        view_preference_smoke_expect_fallback(a,.Relationships)
        smoke_expect(a.relation_depth==1 && a.relation_focus==s.constant.key && len(a.view.nodes)==2,"Left depth arrow returns the constant's neighborhood to its direct user")
    case 50:
        view_preference_smoke_expect_procedure(a,s.helper,.Relationships)
        g:=current_graph(a)
        smoke_expect(a.relation_focus==s.helper.key && abs(g.pan.x-s.relationship_pan.x)<0.01 && abs(g.pan.y-s.relationship_pan.y)<0.01 && abs(g.zoom-s.relationship_zoom)<0.0001,"Reset layout restores the focused relationship camera")
        for node in g.nodes { smoke_expect(node.layout_origin==node.position,"Reset layout restores each generated node position") }
    case 56: view_preference_smoke_expect_procedure(a,s.helper,.VisualCode)
    case 98: view_preference_smoke_expect_procedure(a,s.helper,.Relationships)
    case 68:
        view_preference_smoke_expect_container(a,.File,.VisualCode)
        smoke_expect(a.source_location.file==s.main.source.file,"File label selects source inspection without treating its first procedure as selected")
        row,_,ok:=catalog_explorer_smoke_row(a,s.file_key); smoke_expect(ok && row.expanded,"Selecting a file label keeps its declarations expanded")
    case 74:
        view_preference_smoke_expect_container(a,.File,.VisualCode)
        row,_,ok:=catalog_explorer_smoke_row(a,s.file_key); smoke_expect(ok && !row.expanded,"File disclosure collapses declarations without changing selection applicability")
        set_catalog_tree_expansion(&a.catalog_expanded,s.file_key,true)
    case 86:
        view_preference_smoke_expect_container(a,.Directory,.Relationships)
        row,_,ok:=catalog_explorer_smoke_row(a,s.directory_key); smoke_expect(ok && row.expanded,"Selecting a folder label keeps its descendants expanded")
    case 92:
        view_preference_smoke_expect_container(a,.Directory,.Relationships)
        row,_,ok:=catalog_explorer_smoke_row(a,s.directory_key); smoke_expect(ok && !row.expanded,"Folder disclosure collapses descendants without changing selection applicability")
        set_catalog_tree_expansion(&a.catalog_expanded,s.directory_key,true)
    case 120:
        smoke_expect(a.view_mode==.VisualCode && strings.has_prefix(a.view_key,"body:") && a.body_entry_key==s.main.key && a.selected==s.source_store && visual_code_view_available(a),"Selecting a source body Store retains the enclosing procedure's applicability")
    case 122: view_preference_smoke_expect_fallback(a,.VisualCode)
    case 128:
        view_preference_smoke_expect_procedure(a,s.main,.VisualCode)
    case 135:
        g:=current_graph(a)
        smoke_expect(a.view_mode==.VisualCode && !a.viewing && g.id==s.authored && a.selected==s.store && visual_code_view_available(a),"Selecting an authored Store keeps its enclosing Visual Code available")
    case 142: smoke_expect(type_root_view(a) && visual_code_view_available(a),"A types-only project starts with a type definition in flow")
    case 147,163:
        smoke_expect(a.view_mode==.Relationships && a.relation_focus=="" && selected_catalog_entry(a)!=nil && a.relation_overview==(scenario_frame==163),
                     fmt.tprintf("Project maps open from View and preserve the selected declaration (step %d, %v, focus %q, selected %v, overview %v)",
                                 scenario_frame,a.view_mode,a.relation_focus,a.entry_key,a.relation_overview))
        if scenario_frame==147 {
            header:=ui.get_container(&a.ui,"Graph tabs")
            smoke_expect(!a.relationship_files.active && len(a.relationship_files.frames)==0,"Package cards have no outer frame")
            card:=a.package_cards[a.view.nodes[0].id]
            smoke_expect(!a.view.nodes[0].collapsed && len(card.files)==1 && card.files[0]=="types.odin","Project packages opens with files inside the package card")
            sidebar_smoke_capture(a,"project-packages.png")
            smoke_expect(graph_header_extra_height(a,a.graph_workspace.width)==0,"Project packages leaves room for the canvas without a filter row")
            for command in a.ui.commands {
                label,ok:=command.variant.(ui.Command_Text)
                if !ok || !ui.contains(header.rect,label.pos) { continue }
                smoke_expect(label.str!="Group by file" && label.str!="Call paths" && !strings.has_prefix(label.str,"Depth "),
                             "Project packages omits grouping, call paths and depth controls")
                smoke_expect(label.str!="All","Project packages has no All filter")
                for filter in RELATIONSHIP_FILTER_LABELS {
                    smoke_expect(label.str!=filter,"Project packages has no relationship checkboxes")
                }
            }
        }
    case 152:
        entry:=relationship_workspace_entry(a)
        smoke_expect(a.selected==0 && entry!=nil && a.relation_focus=="","Clearing the canvas selection preserves the selected declaration and project map")
    case 169:
        entry:=selected_catalog_entry(a)
        smoke_expect(entry!=nil && a.relation_focus==entry.key && len(a.view.nodes)==1,"Returning from Source opens the selected declaration despite the cached project map")
    case 174,177,181:
        expected:=e.ALL_RELATIONSHIP_CATEGORIES-e.Relationship_Filter{.Data,.Import}
        if scenario_frame>=181 { expected-={.Uncertain} }
        smoke_expect(a.relation_overview && a.relation_focus=="" && selected_catalog_entry(a)==nil && active_relationship_filters(a)==expected,
                     "Project overview can toggle Data and Uncertain without a selected declaration")
    case 182,184:
        wanted:=Tab_Action.Packages if scenario_frame==182 else Tab_Action.Overview
        smoke_expect(len(a.tabs.items)==3 && a.tabs.items[a.tabs.active].map_kind==wanted && a.relation_focus=="" && a.relation_overview==(wanted==.Overview),"Each project map reuses its own tab")
        _,symbol:=editor_tab_caption(a)
        smoke_expect(wanted==.Packages && symbol==Catalog_Tree_Kind.Directory || wanted==.Overview && symbol==ui.Icon.BRAND,"Project maps use the folder and graph symbols")
        expected:=e.Relationship_Filter{.Import} if wanted==.Packages else e.Relationship_Filter{.Call,.Type}
        smoke_expect(active_relationship_filters(a)==expected,"Project packages displays imports and Project overview remembers its filters")
    case 187:
        smoke_expect(type_root_view(a) && len(a.view.nodes)==1 && selected_catalog_entry(a)!=nil && a.view.pan=={137,-91} && a.view.zoom==.79,"The original type, selection and camera survive both project-map tabs")
        // Restore this test project's local authoring mode for the normal
        // shutdown save; the source-only catalog above was a transient probe.
        a.explore_only=false
        s.done=true
        fmt.println("View preference smoke passed: types remain in flow, including types-only startup; unavailable selections retain muted controls; explicit view choices and current declaration identity are preserved; file/folder disclosures and procedure contexts remain correct.")
        return true
    }
    return false
}
