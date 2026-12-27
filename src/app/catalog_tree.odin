package main

@(require)
import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:path/filepath"
import "core:slice"
import "core:strconv"
import "core:strings"
import e "../engine"

Catalog_Tree_Kind :: enum { Directory, File, Declaration }
Catalog_Tree_Row :: struct {
    key, label, source_file, directory: string,
    depth: int,
    kind: Catalog_Tree_Kind,
    entry_index: int,
    language:Source_Language,
    foreign_index:int,
    has_children, expanded: bool,
    exclusion:e.Exclusion_Reason,
}
Catalog_Tree_Node :: struct {
    row: Catalog_Tree_Row,
    parent: int,
    sort_label: string,
    // Leaf rows and their UI keys are created only when their parent is expanded.
    declarations: [dynamic]int,
    foreign_file:Foreign_Tree_File,
    foreign_matches:[dynamic]int,
    default_expanded: bool,
    preview_pending:bool,
    children: [dynamic]int,
    physical, visible, revealed, revealed_children: bool,
    visible_count:int, // Direct items or symbols in the current filter projection.
    first_match: int, // One-based catalog index of the first matching declaration.
}

Catalog_Tree_Expansion :: struct {
    states: map[string]bool,
    revision: u64,
    changed_key: string,
}

// Reuse lowercase ASCII text and keep the standard case conversion for Unicode.
catalog_tree_lower_text :: proc(value:string) -> string {
    uppercase:=false
    for ch in transmute([]u8)value {
        if ch>=128 { return strings.to_lower(value,context.temp_allocator) }
        if ch>='A' && ch<='Z' { uppercase=true }
    }
    if !uppercase { return value }
    lower:=make([]u8,len(value),context.temp_allocator)
    for ch,index in transmute([]u8)value {
        lower[index]=ch+('a'-'A') if ch>='A' && ch<='Z' else ch
    }
    return string(lower)
}

// Tree keys describe the source rather than its presentation. A project refresh
// or a changed filter therefore preserves the user's folder expansion choices.
catalog_tree_canonical_path :: proc(path:string) -> string {
    context.allocator=context.temp_allocator
    result:=e.canonical_path(path)
    when ODIN_OS==.Windows { result=catalog_tree_lower_text(result) }
    return result
}
catalog_tree_path_key :: proc(kind:Catalog_Tree_Kind,path:string) -> string {
    return catalog_tree_canonical_key(kind,catalog_tree_canonical_path(path))
}
catalog_tree_canonical_key :: proc(kind:Catalog_Tree_Kind,path:string) -> string {
    prefix:="directory:"; if kind==.File { prefix="file:" }
    return strings.concatenate({prefix,path},context.temp_allocator)
}
catalog_tree_path_within :: proc(root,path:string) -> bool {
    // Both arguments are canonical, with forward slashes and Windows casing.
    prefix:=strings.trim_right(root,"/")
    return path==root || len(path)>len(prefix) && path[len(prefix)]=='/' && strings.has_prefix(path,prefix)
}
set_catalog_tree_expansion :: proc(expanded:^Catalog_Tree_Expansion,key:string,open:bool) {
    heap:=runtime.default_context().allocator
    previous,exists:=expanded.states[key]
    if exists && previous==open { return }
    owned_key:=key if exists else strings.clone(key,heap)
    expanded.states[owned_key]=open
    changed_key:=strings.clone(key,heap)
    delete(expanded.changed_key,heap)
    expanded.changed_key=changed_key
    expanded.revision+=1
}
toggle_catalog_tree_branch :: proc(expanded:^Catalog_Tree_Expansion,row:Catalog_Tree_Row) {
    if row.kind!=.Declaration { set_catalog_tree_expansion(expanded,row.key,!row.expanded) }
}
clear_catalog_tree_expansion :: proc(expanded:^Catalog_Tree_Expansion) {
    if len(expanded.states)==0 { return }
    heap:=runtime.default_context().allocator
    for key in expanded.states { delete(key,heap) }
    clear(&expanded.states)
    delete(expanded.changed_key,heap)
    expanded.changed_key=""
    expanded.revision+=1
}

catalog_tree_add_node :: proc(nodes:^[dynamic]Catalog_Tree_Node,indices:^map[string]int,parent:int,row:Catalog_Tree_Row,default_expanded:=false) -> int {
    if index,exists:=indices^[row.key]; exists {
        if row.entry_index>=0 && nodes^[index].row.entry_index<0 { nodes^[index].row.entry_index=row.entry_index }
        return index
    }
    index:=len(nodes^)
    sort_label:=catalog_tree_lower_text(row.label)
    append(nodes,Catalog_Tree_Node{row=row,parent=parent,sort_label=sort_label,default_expanded=default_expanded})
    indices^[row.key]=index
    if parent>=0 { append(&nodes^[parent].children,index) }
    return index
}
catalog_tree_add_directories :: proc(nodes:^[dynamic]Catalog_Tree_Node,indices:^map[string]int,parent:int,base,path:string,project_root:string) -> int {
    if index,exists:=indices^[catalog_tree_path_key(.Directory,path)]; exists { return index }
    relative,ok:=e.relative_path(base,path)
    if !ok { return parent }
    current:=base; current_parent:=parent
    for part in strings.split(relative,"/",context.temp_allocator) {
        if part=="" || part=="." { continue }
        current=e.join_path(current,part)
        default_expanded:=strings.equal_fold(part,"src") && catalog_tree_canonical_path(filepath.dir(current))==catalog_tree_canonical_path(project_root)
        current_parent=catalog_tree_add_node(nodes,indices,current_parent,Catalog_Tree_Row{key=catalog_tree_path_key(.Directory,current),label=part,directory=current,kind=.Directory,entry_index=-1},default_expanded)
    }
    return current_parent
}

// Named Odin collections provide a compact dependency hierarchy instead of
// making the explorer start at the user's drive and home directories.
catalog_tree_dependency_base :: proc(a:^Editor,path:string) -> (base,label:string) {
    if a.project.config.odin_root!="" && e.path_is_within(a.project.config.odin_root,path) {
        return a.project.config.odin_root,filepath.base(a.project.config.odin_root)
    }
    for collection in a.project.config.collections {
        root:=e.resolve_path(a.root,collection.path)
        if e.path_is_within(root,path) { return root,collection.name }
    }
    for configured in a.project.config.library_roots {
        root:=e.resolve_path(a.root,configured)
        if e.path_is_within(root,path) { return root,filepath.base(root) }
    }
    // Unknown external packages still have unique paths and selectable folders.
    return path,e.canonical_path(path)
}
catalog_tree_sort_children :: proc(nodes:^[dynamic]Catalog_Tree_Node,index:int,catalog:^e.Catalog) {
    children:=nodes^[index].children[:]
    slice.sort_by_with_data(children,proc(left,right:int,data:rawptr)->bool {
        nodes:=(^[dynamic]Catalog_Tree_Node)(data)
        a,b:=&nodes^[left],&nodes^[right]
        if a.row.kind!=b.row.kind { return int(a.row.kind)<int(b.row.kind) }
        if a.sort_label!=b.sort_label { return a.sort_label<b.sort_label }
        return a.row.key<b.row.key
    },nodes)
    slice.sort_by_with_data(nodes^[index].declarations[:],proc(left,right:int,data:rawptr)->bool {
        catalog:=(^e.Catalog)(data)
        a,b:=catalog.entries[left].source.offset,catalog.entries[right].source.offset
        if a!=b { return a<b }
        return left<right
    },catalog)
}
catalog_tree_branch_open :: proc(node:^Catalog_Tree_Node,expanded:map[string]bool,filtering:bool) -> bool {
    if value,exists:=expanded[node.row.key]; exists { return value }
    return node.default_expanded || filtering
}

catalog_tree_flatten :: proc(nodes:^[dynamic]Catalog_Tree_Node,index,depth:int,expanded:map[string]bool,filtering:bool,rows:^[dynamic]Catalog_Tree_Row,catalog:^e.Catalog,key_allocator:=context.temp_allocator,sort_children:=true) {
    node:=&nodes^[index]; row:=node.row; row.depth=depth
    row.has_children=len(node.children)>0 || len(node.declarations)>0 || len(node.foreign_matches)>0
    row.expanded=row.has_children && catalog_tree_branch_open(node,expanded,filtering)
    append(rows,row)
    if !row.expanded { return }
    if sort_children { catalog_tree_sort_children(nodes,index,catalog) }
    for child in node.children { catalog_tree_flatten(nodes,child,depth+1,expanded,filtering,rows,catalog,key_allocator,sort_children) }
    append_foreign_tree_rows(node,row,catalog,rows)
    for entry_index in node.declarations {
        append(rows,catalog_tree_declaration_row(row,catalog,entry_index,key_allocator))
    }
}

catalog_tree_declaration_row :: proc(parent:Catalog_Tree_Row,catalog:^e.Catalog,entry_index:int,allocator:mem.Allocator,cached_key:="") -> Catalog_Tree_Row {
    entry:=&catalog.entries[entry_index]
    key:=cached_key
    if key=="" {
        identity:=parent.key
        if parent.kind==.File { identity=parent.key[len("file:"):] }
        offset_buffer,index_buffer:[32]byte
        offset:=strconv.write_int(offset_buffer[:],i64(entry.source.offset),10)
        index:=strconv.write_int(index_buffer[:],i64(entry_index),10)
        key=strings.concatenate({"declaration:",identity,":",entry.key,":",offset,":",index},allocator)
    }
    source_file:=entry.source.file
    if source_file=="" && entry.file!=nil { source_file=entry.file.fullpath }
    return {key=key,label=entry.name,source_file=source_file,kind=.Declaration,depth=parent.depth+1,entry_index=entry_index}
}

catalog_tree_add_package_path :: proc(a:^Editor,nodes:^[dynamic]Catalog_Tree_Node,indices:^map[string]int,project_index,dependencies_index:^int,root,path:string,project_source:bool) -> int {
    if project_source && e.path_is_within(root,path) {
        if project_index^<0 {
            project_index^=catalog_tree_add_node(nodes,indices,-1,{key=catalog_tree_path_key(.Directory,root),label=filepath.base(root),directory=root,kind=.Directory,entry_index=-1},true)
        }
        return catalog_tree_add_directories(nodes,indices,project_index^,root,path,root)
    }
    if dependencies_index^<0 {
        dependencies_index^=catalog_tree_add_node(nodes,indices,-1,{key=fmt.tprintf("dependencies:%s",catalog_tree_canonical_path(root)),label="Dependencies",kind=.Directory,entry_index=-1})
    }
    base,label:=catalog_tree_dependency_base(a,path)
    parent:=catalog_tree_add_node(nodes,indices,dependencies_index^,{key=catalog_tree_path_key(.Directory,base),label=label,directory=base,kind=.Directory,entry_index=-1})
    return catalog_tree_add_directories(nodes,indices,parent,base,path,root)
}

// The active tab may contribute one extra row and its ancestors. Keeping it
// separate from matches leaves all filter settings and result counts intact.
build_catalog_tree_nodes :: proc(a:^Editor,matches:[]int,filtering:bool,reveal:View_Selection={},entry_nodes:[]int=nil) -> (nodes:[dynamic]Catalog_Tree_Node,project_index,dependencies_index,reveal_node:int) {
    previous:=context.allocator; context.allocator=context.temp_allocator; defer { context.allocator=previous }
    project_index,dependencies_index,reveal_node=-1,-1,-1
    if a.catalog==nil { return }
    indices:=make(map[string]int)
    directory_nodes:=make(map[string]int)
    file_nodes:=make(map[string]int)
    package_entries:=make(map[string]int)
    if len(matches)>0 || !filtering || reveal.entry_key!="" || len(a.markdown_paths)>0 {
        for &entry,index in a.catalog.entries {
            if entry.kind==.Package && catalog_visible(a,&entry) { package_entries[catalog_tree_path_key(.Directory,entry.package_path)]=index }
        }
    }
    project_root:=a.catalog.root; if project_root=="" { project_root=a.root }
    if !filtering {
        canonical_root:=catalog_tree_canonical_path(project_root)
        project_index=catalog_tree_add_node(&nodes,&indices,-1,Catalog_Tree_Row{key=catalog_tree_canonical_key(.Directory,canonical_root),label=filepath.base(project_root),directory=project_root,kind=.Directory,entry_index=-1},true)
        for path in a.catalog.directories {
            if !catalog_tree_path_within(canonical_root,catalog_tree_canonical_path(path)) || !a.include_tests && e.source_is_test(path,project_root,a.catalog.test_scope,true) { continue }
            directory_nodes[path]=catalog_tree_add_directories(&nodes,&indices,project_index,project_root,path,project_root)
        }
        for file in a.catalog.files {
            canonical_file:=catalog_tree_canonical_path(file.fullpath)
            if !catalog_tree_path_within(canonical_root,canonical_file) || !a.include_tests && e.source_is_test(file.fullpath,project_root,a.catalog.test_scope) { continue }
            if !a.show_inactive {
                active,known:=a.catalog.file_activity[file]
                if !known { active=e.file_active(file,&a.project.config) }
                if !active { continue }
            }
            path:=filepath.dir(file.fullpath)
            parent,known:=directory_nodes[path]
            if !known {
                parent=catalog_tree_add_directories(&nodes,&indices,project_index,project_root,path,project_root)
                directory_nodes[path]=parent
            }
            file_nodes[file.fullpath]=catalog_tree_add_node(&nodes,&indices,parent,Catalog_Tree_Row{key=catalog_tree_canonical_key(.File,canonical_file),label=filepath.base(file.fullpath),source_file=file.fullpath,kind=.File,entry_index=-1})
        }
        for item in a.catalog.excluded {
            if item.reason==.Tests && !a.include_tests { continue }
            base,label:=project_root,filepath.base(project_root)
            parent:=project_index
            if !catalog_tree_path_within(canonical_root,catalog_tree_canonical_path(item.path)) {
                if !a.include_dependencies { continue }
                if dependencies_index<0 {
                    dependencies_index=catalog_tree_add_node(&nodes,&indices,-1,{key=fmt.tprintf("dependencies:%s",catalog_tree_canonical_path(project_root)),label="Dependencies",kind=.Directory,entry_index=-1})
                }
                directory:=item.path if item.directory else filepath.dir(item.path)
                base,label=catalog_tree_dependency_base(a,directory)
                parent=catalog_tree_add_node(&nodes,&indices,dependencies_index,{key=catalog_tree_path_key(.Directory,base),label=label,directory=base,kind=.Directory,entry_index=-1})
            }
            directory:=item.path if item.directory else filepath.dir(item.path)
            node:=catalog_tree_add_directories(&nodes,&indices,parent,base,directory,project_root)
            if !item.directory {
                node=catalog_tree_add_node(&nodes,&indices,node,{key=catalog_tree_path_key(.File,item.path),label=filepath.base(item.path),source_file=item.path,kind=.File,entry_index=-1})
            }
            nodes[node].row.exclusion=item.reason
        }
        for &node in nodes { node.physical=true }
    }
    complete:=entry_nodes!=nil
    reveal_entry:=catalog_entry_index(a,view_selection_entry(a,reveal))
    count:=len(a.catalog.entries) if complete else len(matches)
    for index in 0..=count {
        entry_index:=reveal_entry
        if index<count { entry_index=index if complete else matches[index] }
        else if reveal_node>=0 { break }
        if entry_index<0 || entry_index>=len(a.catalog.entries) { continue }
        entry:=a.catalog.entries[entry_index]
        path:=entry.package_path
        source_file:=entry.source.file
        if source_file=="" && entry.file!=nil { source_file=entry.file.fullpath }
        if path=="" && source_file!="" { path=filepath.dir(source_file) }
        if path=="" { continue }
        parent,known_directory:=directory_nodes[path]
        if !known_directory {
            parent=catalog_tree_add_package_path(a,&nodes,&indices,&project_index,&dependencies_index,project_root,path,entry.project_source)
            directory_nodes[path]=parent
        }
        if entry.kind==.Package {
            if complete { entry_nodes[entry_index]=parent+1 }
            if !complete || catalog_visible(a,&a.catalog.entries[entry_index]) { nodes[parent].row.entry_index=entry_index }
            if entry_index==reveal_entry { reveal_node=parent }
            continue
        }
        if source_file!="" {
            file_index,known_file:=file_nodes[source_file]
            if !known_file {
                file_index=catalog_tree_add_node(&nodes,&indices,parent,Catalog_Tree_Row{key=catalog_tree_path_key(.File,source_file),label=filepath.base(source_file),source_file=source_file,kind=.File,entry_index=entry_index})
                file_nodes[source_file]=file_index
            }
            parent=file_index
        }
        append(&nodes[parent].declarations,entry_index)
        if complete { entry_nodes[entry_index]=parent+1 }
        if entry_index==reveal_entry { reveal_node=parent }
    }
    if reveal_entry>=0 && reveal_node>=0 && a.catalog.entries[reveal_entry].kind==.Package {
        reveal_node=nodes[reveal_node].parent
    }
    for path in a.markdown_paths {
        if !a.include_tests && e.source_is_test(path,project_root,a.catalog.test_scope) { continue }
        if filtering && !markdown_tree_matches(a,filepath.base(path)) { continue }
        parent:=catalog_tree_add_package_path(a,&nodes,&indices,&project_index,&dependencies_index,project_root,filepath.dir(path),true)
        catalog_tree_add_node(&nodes,&indices,parent,{kind=.File,key=catalog_tree_path_key(.File,path),
            label=filepath.base(path),source_file=path,entry_index= -1})
    }
    foreign_tree_nodes(a,&nodes,&indices,&project_index,&dependencies_index,project_root,filtering,complete)
    if reveal.kind==.Container && reveal.path!="" {
        key:=catalog_tree_path_key(reveal.container_kind,reveal.path)
        target,exists:=indices[key]
        if !exists {
            directory:=reveal.path if reveal.container_kind==.Directory else filepath.dir(reveal.path)
            target=catalog_tree_add_package_path(a,&nodes,&indices,&project_index,&dependencies_index,project_root,directory,e.path_is_within(project_root,directory))
            if reveal.container_kind==.File {
                target=catalog_tree_add_node(&nodes,&indices,target,{key=key,label=filepath.base(reveal.path),source_file=reveal.path,kind=.File,entry_index=-1})
            }
        }
        // The folder/file itself is the target. Only its parents need expanding.
        if target>=0 { reveal_node=nodes[target].parent }
    }
    // Ancestor folders retain their package identity even when the search only
    // matches a declaration. The identity never creates an empty extra branch.
    for &node in nodes {
        if node.row.kind==.Directory { if index,exists:=package_entries[node.row.key]; exists { node.row.entry_index=index } }
    }
    return
}

build_catalog_tree :: proc(a:^Editor,matches:[]int,expanded:map[string]bool,filtering:bool,reveal:View_Selection={}) -> [dynamic]Catalog_Tree_Row {
    nodes,project_index,dependencies_index,_:=build_catalog_tree_nodes(a,matches,filtering,reveal)
    rows:=make([dynamic]Catalog_Tree_Row,context.temp_allocator)
    if project_index>=0 { catalog_tree_flatten(&nodes,project_index,0,expanded,filtering,&rows,a.catalog) }
    if dependencies_index>=0 { catalog_tree_flatten(&nodes,dependencies_index,0,expanded,filtering,&rows,a.catalog) }
    return rows
}
