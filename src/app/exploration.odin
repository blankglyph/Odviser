package main

import "core:os"
import "core:path/filepath"

import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:strings"
import e "../engine"
import gfx "../desktop"

projection_options :: proc(a:^Editor) -> e.Projection_Options {
    return {include_dependencies=a.include_dependencies,include_tests=a.include_tests,include_inactive=a.show_inactive,
            depth=max(1,a.relation_depth),relationship_filters=a.relationship_filters}
}

active_relationship_filters :: proc(a:^Editor) -> e.Relationship_Filter {
    if filters,custom:=a.relationship_filters.(e.Relationship_Filter); custom { return filters }
    if a.relation_overview { return e.ALL_RELATIONSHIP_CATEGORIES }
    return {e.relationship_category(a.relation_kind)}
}

relationship_projection_options :: proc(a:^Editor) -> e.Projection_Options {
    options:=projection_options(a)
    options.relationship_filters=active_relationship_filters(a)
    return options
}

set_relationship_filters :: proc(a:^Editor,filters:e.Relationship_Filter) {
    g:=current_graph(a)
    if g==nil { return }
    selected_key:=""
    if node:=e.node_by_id(g,a.selected); node!=nil { selected_key=node.callee }
    a.relationship_filters=filters
    reload_relationship_view(a)
    if selected_key!="" {
        for node in a.view.nodes {
            if node.callee==selected_key {
                a.selected=node.id
                a.selection[node.id]=true
                break
            }
        }
    }
}

capture_editor :: proc(a:^Editor,path:string) -> bool {
    destination:=e.absolute_path(path)
    if err:=validate_diagnostic_output(a.local_root,destination,a.root if a.explore_only else ""); err!="" { a.status=err; return false }
    if err:=os.make_directory_all(filepath.dir(destination)); err!=nil && err!=.Exist { a.status="Cannot create the screenshot directory."; return false }
    if !gfx.screenshot(destination) { a.status="Could not save screenshot."; return false }
    return true
}

frame_relationship_view :: proc(a:^Editor,focus:string) {
    frame_graph(a,false)
    g:=current_graph(a); if g==nil || focus=="" || g.zoom>=0.45 { return }
    for node in g.nodes { if node.callee==focus {
        // Keep the starting neighborhood readable; Fit all remains available
        // for the complete graph, and pan/zoom reveals further neighbors.
        g.zoom=0.7
        g.pan={-a.canvas.width*0.25/g.zoom-node.position[0]-e.RELATION_NODE_WIDTH/2,-node.position[1]-56}
        return
    } }
}

open_overview :: proc(a:^Editor,focus:="") {
    if a.view_mode!=.Relationships { a.status="Switch to Relationships to inspect dependencies."; return }
    if a.catalog==nil { return }
    store_view(a)
    a.relation_focus=strings.clone(focus); a.relation_overview=true
    a.view_key=fmt.aprintf("overview:v4:%s:dependencies=%v:tests=%v:inactive=%v:depth=%d:filters=%v",focus,a.include_dependencies,a.include_tests,a.show_inactive,max(1,a.relation_depth),active_relationship_filters(a))
    clear(&a.navigation); mem.dynamic_arena_free_all(&a.view_arena)
    old:=context.allocator; context.allocator=mem.dynamic_arena_allocator(&a.view_arena)
    a.view=e.overview_projection(a.catalog,focus,relationship_projection_options(a)); a.view.name="Relationship overview"
    context.allocator=old; a.viewing=true; a.scope=a.view.root_scope
    a.selected=0; a.inspect_id=0; clear(&a.selection); a.source_location={}
    if !restore_projected_layout(a) { frame_relationship_view(a,focus) }
    set_status(a,"Relationships: %d declarations / %d connections. Select a declaration to inspect its dependencies.",len(a.view.nodes),len(a.view.links))
}

// A project map can be opened from any view. Keep an existing declaration as
// the target of the local filters, even when its card is absent from this map.
open_project_relationships :: proc(a:^Editor,overview:bool,selection:View_Selection,entry:^e.Catalog_Entry) {
    if a.catalog==nil { return }
    _=begin_catalog_selection(a,.Relationships,entry,true)
    a.preferred_view_mode=.Relationships
    if entry==nil { a.visual_code_selection_unavailable=false }
    if overview { open_overview(a) } else { open_relations(a,.Import) }
    if entry!=nil { retain_view_selection(a,selection) }
}

open_declaration_relationships :: proc(a:^Editor,entry:^e.Catalog_Entry) {
    if entry==nil { return }
    if entry.kind==.Package { open_relations(a,.Import,entry.key,keep_filters=true) } else { open_overview(a,entry.key) }
    select_relationship_focus(a,entry)
}

// The focus belongs to the workspace. Canvas selection can move to a neighbor
// or be cleared while the focus is still the subject of the active tab.
relationship_workspace_entry :: proc(a:^Editor) -> ^e.Catalog_Entry {
    if a.catalog==nil { return nil }
    if a.relation_focus=="" { return selected_catalog_entry(a) }
    if entry:=selected_catalog_entry(a); entry!=nil && entry.key==a.relation_focus { return entry }
    if len(a.view.nodes)>0 && a.view.nodes[0].callee==a.relation_focus {
        node:=a.view.nodes[0]
        if entry:=view_selection_entry(a,{entry_key=node.callee,entry_source=node.source}); entry!=nil { return entry }
    }
    return e.catalog_entry(a.catalog,a.relation_focus)
}

reload_relationship_view :: proc(a:^Editor) {
    if a.view_mode!=.Relationships || !a.viewing { return }
    if call_path_active(a) { _=open_call_query(a,a.call_query); return }
    focus:=strings.clone(a.relation_focus)
    if a.relation_overview { open_overview(a,focus) } else { open_relations(a,a.relation_kind,focus,keep_filters=true) }
}

// AST pointers deliberately stay out of the portable inspection report.
Exploration_Declaration :: struct {
    key,name,package_name,package_path,kind,signature,members,documentation,restrictions:string,
    source:e.Source_Location,
    active,conditional,test_file:bool,
}
Exploration_Report :: struct {
    format_version:int,
    source_root,workspace_root,analysis:string,
    file_count:int,
    declarations:[dynamic]Exploration_Declaration,
    relationships:[dynamic]e.Relation,
    diagnostics:[dynamic]e.Diagnostic,
}

save_workspace :: proc(a:^Editor) {
    if err:=save_editor(a); err!="" { a.status=err; return }
    if !a.explore_only { a.status="Project saved"; return }
    a.save_catalog_pending=true
    a.status="Workspace saved. The source catalog will save when indexing finishes."
    service_pending_catalog_save(a)
}

service_pending_catalog_save :: proc(a:^Editor) {
    if !a.save_catalog_pending || a.catalog==nil && !e.job_done(a.index_job) { return }
    a.save_catalog_pending=false
    if err:=save_exploration_catalog(a); err!="" {
        set_status(a,"Workspace saved. Could not save the source catalog. %s",err)
    } else {
        a.status="Workspace and source catalog saved"
    }
}

save_exploration_catalog :: proc(a:^Editor) -> string {
    if a.catalog==nil || a.catalog.cancelled { return "No source catalog is available." }
    destination:=a.root
    if err:=e.validate_project_metadata(destination); err!="" { return err }
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    allocator:=context.allocator
    context.allocator=mem.dynamic_arena_allocator(&arena)
    report:=Exploration_Report{
        format_version=1,source_root=a.root,workspace_root=destination,
        analysis="Static Odin AST relationships. Calls, type uses, global/constant references and imports are conservative; unresolved/conditional connections are flagged. This is not runtime data flow. Non-Odin service and native worker implementations are outside this catalog.",
        file_count=a.catalog.file_count,relationships=a.catalog.relations,diagnostics=a.catalog.diagnostics,
    }
    for entry in a.catalog.entries {
        append(&report.declarations,Exploration_Declaration{
            key=entry.key,name=entry.name,package_name=entry.package_name,package_path=entry.package_path,
            kind=fmt.aprintf("%v",entry.kind),signature=entry.signature,members=entry.members,
            documentation=entry.documentation,restrictions=entry.restrictions,source=entry.source,
            active=entry.active,conditional=entry.conditional,test_file=entry.test_file,
        })
    }
    data,err:=json.marshal(report,{pretty=true,use_enum_names=true})
    if err!=nil { return "Could not encode the source catalog." }
    context.allocator=allocator
    return e.write_metadata_file(e.join_path(e.metadata_dir(destination),"catalog.json"),data)
}
