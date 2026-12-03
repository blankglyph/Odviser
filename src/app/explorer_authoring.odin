package main

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import e "../engine"
import ui "../ui"

explorer_write_error :: proc(a:^Editor,path:string) -> string {
    if a.explore_only { return "This source project is read-only. Open a writable Odviser project to create files and declarations." }
    if a.protected_project { return "The project metadata is unreadable. Open another project before authoring." }
    return e.source_write_error(a.local_root,a.root,path,&a.project)
}

explorer_create_under_selection :: proc(a:^Editor,kind:e.Source_Item) {
    a.explorer_context_path=strings.clone(catalog_browse_parent(a))
    a.explorer_context_kind=.Directory
    explorer_begin_create(a,kind)
}

explorer_begin_create :: proc(a:^Editor,kind:e.Source_Item) {
    a.explorer_action=kind; a.explorer_error=""
    text_set(&a.explorer_name,""); text_set(&a.explorer_type,""); text_set(&a.explorer_value,""); text_set(&a.explorer_params,""); text_set(&a.explorer_results,"")
    switch kind {
    case .Directory: text_set(&a.explorer_name,"new_directory")
    case .File:
        text_set(&a.explorer_name,"new_file.odin"); text_set(&a.explorer_package,e.source_package_name(a.explorer_context_path))
    case .Procedure: text_set(&a.explorer_name,"new_proc")
    case .Import: text_set(&a.explorer_value,"core:fmt")
    case .Struct: text_set(&a.explorer_name,"New_Type"); text_set(&a.explorer_params,"value:i32")
    case .Enum: text_set(&a.explorer_name,"New_Enum"); text_set(&a.explorer_value,"Idle, Active")
    case .Union: text_set(&a.explorer_name,"New_Union"); text_set(&a.explorer_type,"i32, string")
    case .Alias: text_set(&a.explorer_name,"New_Type"); text_set(&a.explorer_type,"i32")
    case .Constant: text_set(&a.explorer_name,"NEW_CONSTANT"); text_set(&a.explorer_value,"0")
    case .Global: text_set(&a.explorer_name,"new_global"); text_set(&a.explorer_type,"i32"); text_set(&a.explorer_value,"0")
    case .ForeignImport: text_set(&a.explorer_name,"library"); text_set(&a.explorer_value,"system:library")
    case .Declaration: text_set(&a.explorer_value,"New_Value :: 0")
    }
    a.popup=.ExplorerCreate; ui.set_focus(&a.ui,0)
}

explorer_reveal :: proc(a:^Editor,path:string,kind:Catalog_Tree_Kind) {
    current:=filepath.dir(path)
    for e.path_is_within(a.root,current) {
        key:=catalog_tree_path_key(.Directory,current)
        set_catalog_tree_expansion(&a.catalog_expanded,key,true)
        if same_path(current,a.root) { break }; current=filepath.dir(current)
    }
    if kind==.File {
        key:=catalog_tree_path_key(.File,path)
        set_catalog_tree_expansion(&a.catalog_expanded,key,true)
    }
    text_set(&a.query,""); text_set(&a.filter_package,""); text_set(&a.filter_tag,""); a.hidden_catalog_kinds={}; a.favorite_only=false
    a.explorer_reveal_path=strings.clone(path)
    refresh_index(a,restart=true)
}

explorer_create_submit :: proc(a:^Editor) -> bool {
    path:=a.explorer_context_path; kind:=a.explorer_action
    if err:=explorer_write_error(a,path); err!="" { a.explorer_error=err; return false }
    if kind==.Directory || kind==.File {
        created,err:=e.create_source_container(a.local_root,a.root,path,text_get(&a.explorer_name),text_get(&a.explorer_package),kind,&a.project)
        if err!="" { a.explorer_error=err; return false }
        container_kind:=Catalog_Tree_Kind.Directory; if kind==.File { container_kind=.File }
        explorer_reveal(a,created,container_kind); select_catalog_container(a,container_kind,created)
        a.popup=.None; set_status(a,"Created %s",filepath.base(created)); return true
    }
    name:=strings.trim_space(text_get(&a.explorer_name)); value:=strings.trim_space(text_get(&a.explorer_value)); type_name:=strings.trim_space(text_get(&a.explorer_type))
    if kind!=.Import && kind!=.Declaration && !e.valid_identifier(name) { a.explorer_error="Enter a valid Odin identifier."; return false }
    declaration:=""
    switch kind {
    case .Directory,.File: return false
    case .Procedure:
        return explorer_create_procedure(a)
    case .Import:
        if name!="" && !e.valid_identifier(name) { a.explorer_error="Enter a valid import alias, or leave it empty."; return false }
        if value=="" { a.explorer_error="Enter an import path."; return false }
        declaration=fmt.aprintf("import %s %q",name,value); name=""
    case .Struct:
        fields,err:=e.parse_parameters(&a.project,text_get(&a.explorer_params)); if err!="" { a.explorer_error=err; return false }
        b:strings.Builder; strings.write_string(&b,e.cat(name," :: struct {\n"))
        for field in fields { strings.write_string(&b,fmt.tprintf("    %s: %s,\n",field.name,field.type_name)) }
        strings.write_string(&b,"}"); declaration=strings.to_string(b)
    case .Enum:
        if value=="" { a.explorer_error="Enter at least one enum member."; return false }
        b:strings.Builder; strings.write_string(&b,e.cat(name," :: enum {\n"))
        seen:=make(map[string]bool,context.temp_allocator)
        for raw_member in strings.split(value,",",context.temp_allocator) {
            member:=strings.trim_space(raw_member); if !e.valid_identifier(member) || seen[member] { a.explorer_error="Enum members must be unique Odin identifiers."; return false }
            seen[member]=true; strings.write_string(&b,fmt.tprintf("    %s,\n",member))
        }
        strings.write_string(&b,"}"); declaration=strings.to_string(b)
    case .Union: declaration=e.cat(name," :: union { ",type_name," }")
    case .Alias: declaration=fmt.aprintf("%s :: %s",name,type_name)
    case .Constant: declaration=fmt.aprintf("%s :: %s",name,value)
    case .Global:
        if value=="" { declaration=fmt.aprintf("%s: %s",name,type_name) }
        else if type_name=="" { declaration=fmt.aprintf("%s := %s",name,value) }
        else { declaration=fmt.aprintf("%s: %s = %s",name,type_name,value) }
    case .ForeignImport: declaration=fmt.aprintf("foreign import %s %q",name,value)
    case .Declaration: declaration=value; name=""
    }
    _,err:=e.append_source_declaration(a.local_root,a.root,path,declaration,name,&a.project)
    if err!="" { a.explorer_error=err; return false }
    a.dirty=true; explorer_reveal(a,path,.File); select_catalog_container(a,.File,path)
    a.popup=.None; a.status="Declaration added to the selected file."; return true
}

explorer_create_ui :: proc(a:^Editor) {
    ctx:=&a.ui; kind:=a.explorer_action
    row(ctx,18); ui.label(ctx,fmt.tprintf("Create %v in",kind)); row(ctx,45); ui.text(ctx,a.explorer_context_path)
    if kind==.Import { field(ctx,"Alias (optional)",&a.explorer_name) }
    else if kind!=.Declaration { field(ctx,"Name",&a.explorer_name) }
    switch kind {
    case .Directory:
    case .File: field(ctx,"Package",&a.explorer_package)
    case .Procedure: field(ctx,"Inputs: name:type, name:type",&a.explorer_params); field(ctx,"Results: name:type, name:type",&a.explorer_results)
    case .Import: field(ctx,"Import path",&a.explorer_value)
    case .Struct: field(ctx,"Fields: name:type, name:type",&a.explorer_params)
    case .Enum: field(ctx,"Members separated by commas",&a.explorer_value)
    case .Union: field(ctx,"Types separated by commas",&a.explorer_type)
    case .Alias: field(ctx,"Underlying type",&a.explorer_type)
    case .Constant: field(ctx,"Value expression",&a.explorer_value)
    case .Global: field(ctx,"Type (optional with an initializer)",&a.explorer_type); field(ctx,"Initializer (optional with a type)",&a.explorer_value)
    case .ForeignImport: field(ctx,"Library path",&a.explorer_value)
    case .Declaration: field(ctx,"Complete Odin declaration",&a.explorer_value)
    }
    if a.explorer_error!="" { row(ctx,60); ui.text(ctx,a.explorer_error) }
    columns(ctx,2,28)
    if button(ctx,"Create") { _=explorer_create_submit(a) }
    if button(ctx,"Cancel") { close_popup(a) }
}

explorer_create_procedure :: proc(a:^Editor) -> bool {
    path:=a.explorer_context_path; name:=strings.trim_space(text_get(&a.explorer_name))
    if err:=e.source_name_error(a.root,path,name,&a.project); err!="" { a.explorer_error=err; return false }
    data,read_error:=os.read_entire_file(path,context.allocator)
    if read_error!=nil { a.explorer_error="Cannot read the selected file."; return false }
    file,parse_error:=e.parse_source_file(path,string(data)); if parse_error!="" { a.explorer_error=parse_error; return false }
    params,pe:=e.parse_parameters(&a.project,text_get(&a.explorer_params)); results,re:=e.parse_parameters(&a.project,text_get(&a.explorer_results))
    if pe!="" || re!="" { a.explorer_error="Invalid signature; use name:type fields."; return false }
    directory,_:=e.relative_path(a.root,filepath.dir(path)); if directory=="" { directory="." }
    checkpoint(a)
    id:=e.create_graph(&a.project,strings.clone(name),strings.clone(directory),strings.clone(file.pkg_name)); g:=e.graph_by_id(&a.project,id)
    g.source_file=strings.clone(filepath.base(path)); g.params=params; g.results=results; e.sync_signature(&a.project,id)
    previous:=e.scope_by_id(g,g.root_scope).entry
    ret:=e.create_node(&a.project,g,.Return,g.root_scope,{420,0})
    // Start with a valid zero-value return; every result is editable in the graph.
    for param,index in g.results {
        declare:=e.create_node(&a.project,g,.Declare,g.root_scope,{f32(index)*260,0},param.type_name)
        n:=e.node_by_id(g,declare); n.name=fmt.aprintf("result_value_%d",index)
        before:=e.node_by_id(g,previous); _=e.connect(&a.project,g,previous,before.outputs[0].id,declare,n.inputs[0].id)
        ret_node:=e.node_by_id(g,ret); _=e.connect(&a.project,g,declare,n.outputs[1].id,ret,ret_node.inputs[index+1].id)
        previous=declare
    }
    before:=e.node_by_id(g,previous); ret_node:=e.node_by_id(g,ret)
    _=e.connect(&a.project,g,previous,before.outputs[0].id,ret,ret_node.inputs[0].id)
    files,diagnostics:=e.generate(&a.project,a.root,path)
    err:=""; if len(diagnostics)>0 { err=diagnostics[0].message } else { err=e.write_generated(a.root,&a.project,files[:],local_root=a.local_root) }
    if err!="" { pop(&a.project.graphs); a.explorer_error=err; return false }
    explorer_reveal(a,path,.File); open_graph(a,id); frame_graph(a,false); a.popup=.None; a.status="Created an editable procedure in the selected file."; return true
}

explorer_authored_graph :: proc(a:^Editor,entry:^e.Catalog_Entry) -> e.Id {
    if a.explore_only || entry==nil || entry.kind!=.Procedure { return 0 }
    for &g in a.project.graphs {
        if g.source_file!="" && g.name==entry.name && same_path(e.join_path(a.root,g.package_dir,g.source_file),entry.source.file) { return g.id }
    }
    return 0
}
