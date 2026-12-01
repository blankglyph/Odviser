package main

import "core:fmt"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strings"
import e "../engine"

Import_View_State :: struct {
    key,original,error:string,
    description:e.Import_Description,
    alias,path:Text_Buffer,
    required:bool,
}

import_root_view :: proc(a:^Editor) -> bool { return a.view_mode==.VisualCode && a.viewing && strings.has_prefix(a.view_key,"import-root:") }

load_import_view :: proc(a:^Editor,entry:^e.Catalog_Entry,reset:=false) {
    if !e.ensure_entry_syntax(a.catalog,entry) { return }
    if entry==nil || entry.file==nil { a.import_view={}; return }
    if !reset && a.import_view.key==entry.key && a.import_view.description.source==entry.source && a.import_view.original==entry.file.src { return }
    allocator:=mem.dynamic_arena_allocator(&a.session_arena)
    old:=context.allocator; context.allocator=allocator; defer { context.allocator=old }
    state:=Import_View_State{key=strings.clone(entry.key),original=strings.clone(entry.file.src),description=e.describe_import(entry)}
    d:=&state.description
    d.alias=strings.clone(d.alias); d.path=strings.clone(d.path); d.effective_alias=strings.clone(d.effective_alias)
    d.source.file=strings.clone(d.source.file); d.alias_source.file=d.source.file; d.path_source.file=d.source.file
    text_set(&state.alias,d.alias); text_set(&state.path,d.path); state.required=d.required
    a.import_view=state
}

open_import_root :: proc(a:^Editor,entry:^e.Catalog_Entry,keep_navigation:=false) {
    if entry==nil || entry.kind!=.Import || a.view_mode!=.VisualCode { return }
    if wait_for_catalog_syntax(a,entry,keep_navigation) { return }
    store_view(a); forget_view_selection(a)
    if !keep_navigation { clear(&a.navigation) }
    load_import_view(a,entry)
    a.visual_code_selection_unavailable=false; a.body_entry_key=""; a.body_source={}; a.relation_focus=""; a.relation_overview=false
    a.visual_code_root_key=strings.clone(entry.key); a.visual_code_root_source=entry.source; a.visual_code_root_source.file=strings.clone(entry.source.file)
    relative,_:=e.relative_path(a.root,entry.source.file)
    a.view_key=fmt.aprintf("import-root:v1:%s::%s:%d",relative,entry.name,entry.source.offset)
    set_catalog_selected_entry(a,entry)
    mem.dynamic_arena_free_all(&a.view_arena)
    old:=context.allocator; context.allocator=mem.dynamic_arena_allocator(&a.view_arena)
    a.view=e.import_definition_projection(entry,&a.import_view.description)
    context.allocator=old
    a.viewing=true; a.scope=a.view.root_scope; a.selected=0; a.inspect_id=0; clear(&a.selection)
    a.source_location={}; a.source_scroll=0; a.source_tab=0
    if len(a.view.nodes)>0 { a.selected=a.view.nodes[0].id; a.selection[a.selected]=true }
    if !restore_projected_layout(a) { frame_graph(a,false); a.view.zoom=min(1,a.view.zoom) }
    a.status="Import: edit the alias and package path, then Apply. An empty alias uses the path's default name."
}

import_view_write_error :: proc(a:^Editor) -> string {
    state:=&a.import_view
    if err:=explorer_write_error(a,state.description.source.file); err!="" { return err }
    if len(state.description.path)>=len(state.path.bytes) { return "This import path is too long for the edit field." }
    if state.description.using_import { return "This compiler does not support using import; edit its source first." }
    // Generated imports are owned by call nodes; editing their source alone
    // would be lost on Generate. Handwritten imports in merged files are editable.
    start,finish:=strings.index(state.original,e.SOURCE_GRAPH_BEGIN),strings.index(state.original,e.SOURCE_GRAPH_END)
    if filepath.base(state.description.source.file)=="odviser_generated.odin" || start>=0 && finish>start && state.description.source.offset>start && state.description.source.offset<finish {
        return "This import is generated from call nodes. Edit those nodes to change it."
    }
    return ""
}

import_view_destination :: proc(a:^Editor) -> (path,status:string) {
    entry:=visual_code_entry_identity(a,a.import_view.key,a.import_view.description.source,.Import)
    if entry==nil { return "","Import no longer indexed" }
    draft:=text_get(&a.import_view.path)
    if err:=e.import_fields_error(text_get(&a.import_view.alias),draft); err!="" { return "",err }
    path=e.import_destination(&a.project.config,entry.package_path,draft)
    if path=="" { return "","Collection not configured" }
    if !os.is_directory(path) { return path,"Package directory not found" }
    if !entry.active { return path,"Inactive for current target" }
    return path,"Package directory found"
}

import_view_update_graphs :: proc(a:^Editor,path:string,description:^e.Import_Description,alias,import_path:string) {
    effective:=e.import_effective_alias(alias,import_path)
    for &g in a.project.graphs {
        destination:=e.join_path(a.root,g.package_dir,e.graph_source_filename(&g))
        if g.read_only || !same_path(destination,path) { continue }
        for &parameter in g.params { parameter.type_name=e.renamed_import_qualifiers(parameter.type_name,description.effective_alias,effective) }
        for &result in g.results { result.type_name=e.renamed_import_qualifiers(result.type_name,description.effective_alias,effective) }
        for &node in g.nodes {
            if node.import_alias==description.effective_alias && node.import_path==description.path {
                if import_path!=description.path && node.callee_id!=0 {
                    if target:=e.graph_by_id(&a.project,node.callee_id); target!=nil { node.callee=strings.clone(target.name) }
                    node.callee_id=0
                }
                node.import_alias=strings.clone(effective); node.import_path=strings.clone(import_path)
            }
            node.type_name=e.renamed_import_qualifiers(node.type_name,description.effective_alias,effective)
            for &input in node.inputs {
                input.type_name=e.renamed_import_qualifiers(input.type_name,description.effective_alias,effective)
                if input.has_default && input.type_name!="string" && input.type_name!="cstring" { input.default_value=e.renamed_import_qualifiers(input.default_value,description.effective_alias,effective) }
            }
            for &output in node.outputs { output.type_name=e.renamed_import_qualifiers(output.type_name,description.effective_alias,effective) }
            if node.kind==.Literal && node.type_name!="string" && node.type_name!="cstring" { node.value=e.renamed_import_qualifiers(node.value,description.effective_alias,effective) }
        }
    }
}

import_view_apply :: proc(a:^Editor) -> bool {
    state:=&a.import_view
    entry:=visual_code_entry_identity(a,state.key,state.description.source,.Import)
    if entry==nil { state.error="Refresh and select this import again before editing."; return false }
    if err:=import_view_write_error(a); err!="" { state.error=err; return false }
    updated,err:=e.edited_import_source(state.original,&state.description,text_get(&state.alias),text_get(&state.path),state.required)
    if err!="" { state.error=err; return false }
    if updated==state.original { state.error=""; a.status="Import is unchanged."; return true }
    // Obtain the new source identity from the patched AST, not the old alias.
    parsed,parse_error:=e.parse_source_file(entry.source.file,updated)
    if parse_error!="" { state.error=parse_error; return false }
    index:=-1
    for imp,i in entry.file.imports { if imp.pos.offset==entry.source.offset { index=i; break } }
    if index<0 || index>=len(parsed.imports) { state.error="The import list changed. Refresh before editing."; return false }
    offset:=parsed.imports[index].pos.offset; path:=strings.clone(entry.source.file)
    if err=e.save_declaration_source(a.local_root,a.root,path,state.original,updated,&a.project,"import"); err!="" { state.error=err; return false }
    import_view_update_graphs(a,path,&state.description,text_get(&state.alias),text_get(&state.path))
    a.dirty=true; reindex_declaration_view(a,.Import,path,offset=offset)
    return true
}

import_view_load_package :: proc(a:^Editor) {
    state:=&a.import_view
    if text_get(&state.alias)!=state.description.alias || text_get(&state.path)!=state.description.path || state.required!=state.description.required { state.error="Apply or Revert the import draft before loading its package."; return }
    destination,status:=import_view_destination(a)
    if destination=="" || !os.is_directory(destination) { state.error=status; return }
    for path in a.project.config.loaded_packages { if same_path(path,destination) { a.status="This package is already loaded."; return } }
    append(&a.project.config.loaded_packages,strings.clone(destination)); a.dirty=true
    reindex_declaration_view(a,.Import,state.description.source.file,offset=state.description.source.offset)
}
