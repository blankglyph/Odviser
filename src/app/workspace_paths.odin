package main

import "core:os"
import "core:slice"
import "core:strings"
import e "../engine"

// A workspace is a set of bookmarks. Project files use ./ paths on disk,
// while the editor and catalog use native absolute filenames and slash keys.
Workspace_Paths :: struct {
    root:string,
    saving:bool,
    catalog:^e.Catalog,
    resolved:map[string]string,
    indexed:map[string]string,
    rechecking,skipped:bool,
}

// The portable writer never emits parent references. Check before joining:
// cleaning first would discard the component that changed the path's meaning.
workspace_relative_path :: proc(file:string) -> bool {
    context.allocator=context.temp_allocator
    if strings.contains(file,"\x00") { return false }
    when ODIN_OS==.Windows {
        if strings.contains(file,":") || strings.has_prefix(file,"\\") || strings.has_prefix(file,"/") { return false }
    }
    for part in strings.split(e.replace_text(file,"\\","/"),"/",context.temp_allocator) {
        if part==".." { return false }
        when ODIN_OS==.Windows {
            if part!="." && (strings.has_suffix(part,".") || strings.has_suffix(part," ")) { return false }
        }
    }
    return true
}

workspace_file :: proc(p:^Workspace_Paths,file:string,expansion:=false) -> string {
    if file=="" { return "" }
    if result,ok:=p.resolved[file]; ok { return result }
    result:=""
    if p.saving {
        result=file
        if e.path_is_within(p.root,file) {
            if rel,ok:=e.relative_path(p.root,file); ok {
                result="." if rel=="." || rel=="" else e.cat("./",rel)
            }
        }
    } else if p.rechecking && e.path_is_within(p.root,file) {
        // A previously resolved local bookmark can be an excluded file.
        result=file
    } else if !os.is_absolute_path(file) && workspace_relative_path(file) {
        candidate:=e.join_path(p.root,file)
        if e.path_is_within(p.root,candidate) { result=candidate }
    } else if os.is_absolute_path(file) && p.catalog!=nil {
        // Keep real dependencies. Never open an old project's file just
        // because it still exists at the path in a copied workspace.
        if p.indexed==nil {
            p.indexed=make(map[string]string,len(p.catalog.sources),context.temp_allocator)
            for source in p.catalog.sources {
                p.indexed[catalog_tree_canonical_path(source.path)]=source.path
            }
        }
        if indexed,ok:=p.indexed[catalog_tree_canonical_path(file)]; ok {
            // A parked bookmark can outlive this index job.
            result=strings.clone(indexed)
        }
    }
    // Expansion keys are compared with catalog labels only. Source bookmarks
    // are checked once per distinct path here and again at the read boundary.
    if !p.saving && !expansion {
        context.allocator=context.temp_allocator
        if result=="" || e.validate_plain_path(result)!="" { result=""; p.skipped=true }
    }
    p.resolved[file]=result
    return result
}

workspace_selection_paths :: proc(p:^Workspace_Paths,s:^View_Selection) {
    s.entry_key=e.declaration_identity(p.root,s.entry_key,p.saving)
    s.view_key=e.layout_identity(p.root,s.view_key,p.saving)
    s.entry_source.file=workspace_file(p,s.entry_source.file)
    s.source.file=workspace_file(p,s.source.file)
    s.path=workspace_file(p,s.path)
}

workspace_location_paths :: proc(p:^Workspace_Paths,n:^Nav_Location) {
    if p.rechecking { n.catalog_selected_index= -1 }
    n.relation_focus=e.declaration_identity(p.root,n.relation_focus,p.saving)
    // open_call_query rebuilds this composite key from the two selections.
    if p.saving && n.kind==.CallPath { n.view_key="" }
    n.view_key=e.layout_identity(p.root,n.view_key,p.saving)
    n.entry_key=e.declaration_identity(p.root,n.entry_key,p.saving)
    n.body_entry_key=e.declaration_identity(p.root,n.body_entry_key,p.saving)
    n.visual_code_root_key=e.declaration_identity(p.root,n.visual_code_root_key,p.saving)
    n.body_source.file=workspace_file(p,n.body_source.file)
    n.visual_code_root_source.file=workspace_file(p,n.visual_code_root_source.file)
    n.call_site.file=workspace_file(p,n.call_site.file)
    workspace_selection_paths(p,&n.call_query.origin)
    workspace_selection_paths(p,&n.call_query.target)
}

workspace_history_paths :: proc(p:^Workspace_Paths,history:^[dynamic]Nav_Location) {
    if len(history^)==0 { return }
    // Saving borrows navigation slices from live and still-parked tabs.
    if p.saving { history^=slice.clone_to_dynamic(history^[:]) }
    for &location in history^ { workspace_location_paths(p,&location) }
}

workspace_expansion_paths :: proc(p:^Workspace_Paths,states:map[string]bool) -> map[string]bool {
    result:map[string]bool
    for key,open in states {
        at:=strings.index_byte(key,':')
        if at<0 { result[key]=open; continue }
        path:=key[at+1:]
        if !p.saving && os.is_absolute_path(path) {
            result[key]=open; continue
        }
        path=workspace_file(p,path,expansion=true)
        if path=="" { continue }
        if !p.saving { path=catalog_tree_canonical_path(path) }
        result[e.cat(key[:at+1],path)]=open
    }
    return result
}

workspace_tab_paths :: proc(p:^Workspace_Paths,tab:^Workspace_Tab_State) {
    tab.source_file=workspace_file(p,tab.source_file)
    tab.source_location.file=workspace_file(p,tab.source_location.file)
    workspace_selection_paths(p,&tab.selection)
    if graph,ok:=tab.graph.?; ok {
        workspace_location_paths(p,&graph)
        tab.graph=graph
    }
    workspace_history_paths(p,&tab.navigation)
    for &mode in tab.mode_views {
        workspace_selection_paths(p,&mode.selection)
        workspace_location_paths(p,&mode.location)
        workspace_history_paths(p,&mode.navigation)
        mode.source_identity.file=workspace_file(p,mode.source_identity.file)
    }
}

workspace_expansions :: proc(state:^Workspace_State,a:^Editor,saving:bool) {
    p:=Workspace_Paths{root=a.root,saving=saving,resolved=make(map[string]string,context.temp_allocator)}
    state.expanded=workspace_expansion_paths(&p,state.expanded)
    state.filtered_expanded=workspace_expansion_paths(&p,state.filtered_expanded)
}
