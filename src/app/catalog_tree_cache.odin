package main

import "base:runtime"
import "core:fmt"
import "core:hash"
import "core:mem"
import "core:strings"
import e "../engine"

// The catalog owns entry identities and the arena owns the sorted paths and
// lazily generated leaf rows. Search and reveal project the same hierarchy.
Catalog_Tree_Cache :: struct {
    arena:mem.Dynamic_Arena,
    preview:Explorer_Preview,
    initialized,valid,matches_valid,hierarchy_valid,projection_valid,filtering,rows_valid:bool,
    catalog:^e.Catalog,
    layout_hash,match_hash,expansion_revision:u64,
    expansion:^Catalog_Tree_Expansion,
    entry_count,file_count,directory_count:int,
    entry_data,file_data,directory_data:rawptr,
    matches:[dynamic]int,
    foreign_count:int,
    nodes:[dynamic]Catalog_Tree_Node,
    paths:map[string]int,
    // One-based indices. Entries sharing a key link in catalog order so a
    // reveal can still resolve the exact file and offset of a declaration.
    entries_by_key:map[string]int,
    next_entry_with_key,entry_nodes:[]int,
    entry_matches:[]bool,
    search_names:[]Catalog_Tree_Search_Name,
    leaf_keys:[]string,
    rows:[dynamic]Catalog_Tree_Row,
    project_index,dependencies_index,reveal_node,reveal_entry:int,
    match_builds,hierarchy_builds,row_builds:u64,
    neighbors:Catalog_Neighbors,
}
Catalog_Tree_Search_Name :: struct { package_name,qualified_name:string }

// The Relationships inspector's "Related declarations" list for one selected
// declaration. Drawing it used to scan every relation, plus every entry per
// matching relation, on each frame. It is rebuilt only when the selection,
// visibility options, or catalog change; rows refer to entries by index.
CATALOG_NEIGHBOR_ROWS :: 16
Catalog_Neighbor_Row :: struct { id,label:string, other:int }
Catalog_Neighbors :: struct {
    // index_arena lives as long as the catalog; row_arena is reset on every rebuild.
    index_arena,row_arena:mem.Dynamic_Arena,
    initialized,valid,first_index_valid:bool,
    catalog:^e.Catalog,
    entry_data,relation_data:rawptr,
    entry_count,relation_count:int,
    key:string, visibility:u8,
    // First entry per key, matching e.catalog_entry; kept for the catalog's lifetime.
    first_index:map[string]int,
    rows:[dynamic]Catalog_Neighbor_Row,
    shown,incoming,outgoing:int,
    builds:u64,
}

invalidate_catalog_neighbors :: proc(cache:^Catalog_Neighbors) {
    cache.valid=false; cache.first_index_valid=false; cache.catalog=nil; cache.key=""
    cache.first_index=nil; cache.rows=nil
    if cache.initialized { mem.dynamic_arena_free_all(&cache.index_arena); mem.dynamic_arena_free_all(&cache.row_arena) }
}

catalog_neighbor_visibility :: proc(a:^Editor) -> u8 {
    flags:u8
    if a.include_dependencies { flags|=1 }
    if a.include_tests { flags|=2 }
    if a.show_inactive { flags|=4 }
    return flags
}

cached_catalog_neighbors :: proc(a:^Editor,entry:^e.Catalog_Entry) -> ^Catalog_Neighbors {
    cache:=&a.catalog_tree_cache.neighbors
    entry_data,relation_data:=rawptr(raw_data(a.catalog.entries)),rawptr(raw_data(a.catalog.relations))
    same_catalog:=cache.catalog==a.catalog && cache.entry_data==entry_data && cache.relation_data==relation_data &&
        cache.entry_count==len(a.catalog.entries) && cache.relation_count==len(a.catalog.relations)
    visibility:=catalog_neighbor_visibility(a)
    if same_catalog && cache.valid && cache.key==entry.key && cache.visibility==visibility { return cache }
    if !cache.initialized {
        heap:=runtime.default_context().allocator
        mem.dynamic_arena_init(&cache.index_arena,heap,heap); mem.dynamic_arena_init(&cache.row_arena,heap,heap); cache.initialized=true
    }
    if !same_catalog || !cache.first_index_valid {
        invalidate_catalog_neighbors(cache)
        cache.first_index=make(map[string]int,len(a.catalog.entries),mem.dynamic_arena_allocator(&cache.index_arena))
        for candidate,index in a.catalog.entries { if candidate.key not_in cache.first_index { cache.first_index[candidate.key]=index } }
        cache.first_index_valid=true
        cache.catalog=a.catalog; cache.entry_data=entry_data; cache.relation_data=relation_data
        cache.entry_count=len(a.catalog.entries); cache.relation_count=len(a.catalog.relations)
    }
    mem.dynamic_arena_free_all(&cache.row_arena); allocator:=mem.dynamic_arena_allocator(&cache.row_arena)
    cache.rows=make([dynamic]Catalog_Neighbor_Row,allocator)
    cache.key=strings.clone(entry.key,allocator); cache.visibility=visibility
    cache.shown=0; cache.incoming=0; cache.outgoing=0
    seen:=make(map[string]bool,context.temp_allocator)
    for rel in a.catalog.relations {
        other_key:=""; direction:="uses"
        if rel.from_key==entry.key { other_key=rel.to_key; cache.outgoing+=1 }
        else if rel.to_key==entry.key { other_key=rel.from_key; direction="used by"; cache.incoming+=1 }
        else { continue }
        other_index,found:=cache.first_index[other_key]
        if !found || !catalog_visible(a,&a.catalog.entries[other_index]) { continue }
        other:=&a.catalog.entries[other_index]
        id:=fmt.tprintf("%s:%v:%s",direction,rel.kind,other.key)
        if seen[id] { continue }; seen[id]=true
        cache.shown+=1; if cache.shown>CATALOG_NEIGHBOR_ROWS { continue }
        append(&cache.rows,Catalog_Neighbor_Row{id=strings.clone(id,allocator),label=strings.clone(short_text(fmt.tprintf("%s / %v / %s",direction,rel.kind,other.name),48),allocator),other=other_index})
    }
    cache.valid=true; cache.builds+=1
    return cache
}

invalidate_catalog_tree_cache :: proc(cache:^Catalog_Tree_Cache) {
    release_explorer_batch(&cache.preview); cache.preview={}
    cache.valid=false; cache.matches_valid=false; cache.hierarchy_valid=false; cache.projection_valid=false; cache.rows_valid=false
    cache.foreign_count=0; cache.catalog=nil; cache.nodes=nil; cache.paths=nil; cache.entries_by_key=nil; cache.next_entry_with_key=nil
    cache.entry_nodes=nil; cache.entry_matches=nil; cache.search_names=nil; cache.leaf_keys=nil
    cache.reveal_node=-1; cache.reveal_entry=-1; cache.expansion=nil
    clear(&cache.matches); clear(&cache.rows)
    if cache.initialized { mem.dynamic_arena_free_all(&cache.arena) }
    invalidate_catalog_neighbors(&cache.neighbors)
}

destroy_catalog_tree_cache :: proc(cache:^Catalog_Tree_Cache) {
    release_explorer_batch(&cache.preview)
    delete(cache.matches); delete(cache.rows)
    if cache.initialized { mem.dynamic_arena_destroy(&cache.arena) }
    if cache.neighbors.initialized { mem.dynamic_arena_destroy(&cache.neighbors.index_arena); mem.dynamic_arena_destroy(&cache.neighbors.row_arena) }
    cache^={}
}

catalog_tree_hash_text :: proc(value:string,seed:u64) -> u64 {
    result:=hash.fnv64a(transmute([]u8)value,seed)
    return hash.fnv64a([]u8{0},result)
}

catalog_tree_filter_signature :: proc(a:^Editor) -> u64 {
    result:=catalog_tree_hash_text(text_get(&a.query),0xcbf29ce484222325)
    result=catalog_tree_hash_text(text_get(&a.filter_package),result)
    result=catalog_tree_hash_text(text_get(&a.filter_tag),result)
    flags:u8
    if a.favorite_only { flags|=1 }
    if a.include_dependencies { flags|=2 }
    if a.include_tests { flags|=4 }
    if a.show_inactive { flags|=8 }
    if a.explore_only { flags|=16 }
    result=hash.fnv64a(mem.byte_slice(&a.hidden_catalog_kinds,size_of(Catalog_Kinds)),result)
    return hash.fnv64a([]u8{flags},result)
}

catalog_tree_layout_signature :: proc(a:^Editor) -> u64 {
    result:=catalog_tree_hash_text(a.root,u64(catalog_neighbor_visibility(a)))
    if a.catalog!=nil { result=catalog_tree_hash_text(a.catalog.root,result) }
    result=catalog_tree_hash_text(a.project.config.target,result)
    result=catalog_tree_hash_text(a.project.config.odin_root,result)
    for root in a.project.config.library_roots { result=catalog_tree_hash_text(root,result) }
    for collection in a.project.config.collections {
        result=catalog_tree_hash_text(collection.name,result)
        result=catalog_tree_hash_text(collection.path,result)
    }
    return result
}

catalog_tree_match_signature :: proc(a:^Editor) -> u64 {
    result:=catalog_tree_filter_signature(a)
    // Notes do not affect matching. Inspect favorites/tags only while a filter
    // depends on them, including direct edits made by the regression harness.
    if a.favorite_only || a.filter_tag.length>0 {
        for annotation in a.project.annotations {
            result=catalog_tree_hash_text(annotation.key,result)
            if a.favorite_only {
                value:u8; if annotation.favorite { value=1 }
                result=hash.fnv64a([]u8{value},result)
            }
            if a.filter_tag.length>0 { result=catalog_tree_hash_text(annotation.tags,result) }
        }
    }
    return result
}

catalog_tree_search_names :: proc(a:^Editor,cache:^Catalog_Tree_Cache) {
    if cache.search_names!=nil { return }
    allocator:=mem.dynamic_arena_allocator(&cache.arena)
    entries:=cache.catalog.entries
    cache.search_names=make([]Catalog_Tree_Search_Name,len(entries),allocator)
    package_names:=make(map[string]string,context.temp_allocator)
    for &entry in entries {
        if entry.package_name!="" && entry.package_path not_in package_names {
            package_names[entry.package_path]=entry.package_name
        }
    }
    for &entry,index in entries {
        if !catalog_visible(a,&entry) { continue }
        name:=entry.package_name
        if name=="" { name=package_names[entry.package_path] }
        if name=="" { name=entry.name }
        package_name:=catalog_tree_lower_text(name)
        entry_name:=catalog_tree_lower_text(entry.name)
        qualified:=strings.concatenate({package_name,".",entry_name},allocator)
        cache.search_names[index]={qualified[:len(package_name)],qualified}
    }
}

catalog_tree_collect_matches :: proc(a:^Editor,cache:^Catalog_Tree_Cache) {
    clear(&cache.matches)
    query:=strings.to_lower(text_get(&a.query),context.temp_allocator)
    package_filter:=strings.to_lower(text_get(&a.filter_package),context.temp_allocator)
    tag_filter:=strings.to_lower(text_get(&a.filter_tag),context.temp_allocator)
    search_names:=query!="" || package_filter!=""
    if search_names { catalog_tree_search_names(a,cache) }
    annotations:=make(map[string]^e.Annotation,context.temp_allocator)
    if a.favorite_only || tag_filter!="" {
        for &annotation in a.project.annotations {
            if _,exists:=annotations[annotation.key]; !exists { annotations[annotation.key]=&annotation }
        }
    }
    for &entry,index in a.catalog.entries {
        if !catalog_visible(a,&entry) || entry.kind in a.hidden_catalog_kinds { continue }
        if search_names {
            name:=cache.search_names[index]
            if !e.fuzzy_match_lowered(package_filter,name.package_name) || !e.fuzzy_match_lowered(query,name.qualified_name) { continue }
        }
        if a.favorite_only || tag_filter!="" {
            annotation:=annotations[entry.key]
            if a.favorite_only && (annotation==nil || !annotation.favorite) { continue }
            if tag_filter!="" && (annotation==nil || !e.fuzzy_match_lowered(tag_filter,strings.to_lower(annotation.tags,context.temp_allocator))) { continue }
        }
        append(&cache.matches,index)
    }
}

initialize_catalog_tree_cache :: proc(cache:^Catalog_Tree_Cache) {
    if cache.initialized { return }
    heap:=runtime.default_context().allocator
    mem.dynamic_arena_init(&cache.arena,heap,heap)
    cache.matches=make([dynamic]int,heap)
    cache.rows=make([dynamic]Catalog_Tree_Row,heap)
    cache.initialized=true
}

cached_catalog_matches :: proc(a:^Editor) -> [dynamic]int {
    cache:=&a.catalog_tree_cache
    if a.catalog==nil {
        if cache.valid { invalidate_catalog_tree_cache(cache) }
        return cache.matches
    }
    layout:=catalog_tree_layout_signature(a)
    entry_data,file_data,directory_data:=rawptr(raw_data(a.catalog.entries)),rawptr(raw_data(a.catalog.files)),rawptr(raw_data(a.catalog.directories))
    same_layout:=cache.valid && cache.catalog==a.catalog && cache.layout_hash==layout &&
        cache.entry_count==len(a.catalog.entries) && cache.file_count==len(a.catalog.files) && cache.directory_count==len(a.catalog.directories) &&
        cache.entry_data==entry_data && cache.file_data==file_data && cache.directory_data==directory_data
    if !same_layout {
        initialize_catalog_tree_cache(cache)
        invalidate_catalog_tree_cache(cache)
        cache.catalog=a.catalog; cache.layout_hash=layout; cache.valid=true
        cache.entry_count=len(a.catalog.entries); cache.file_count=len(a.catalog.files); cache.directory_count=len(a.catalog.directories)
        cache.entry_data=entry_data; cache.file_data=file_data; cache.directory_data=directory_data
    }
    signature:=catalog_tree_match_signature(a)
    if cache.matches_valid && cache.match_hash==signature { return cache.matches }
    catalog_tree_collect_matches(a,cache)
    cache.match_hash=signature; cache.matches_valid=true; cache.projection_valid=false
    cache.match_builds+=1
    return cache.matches
}

catalog_tree_copy_node :: proc(node:Catalog_Tree_Node,allocator:mem.Allocator) -> Catalog_Tree_Node {
    result:=node
    result.row.key=strings.clone(node.row.key,allocator)
    result.row.label=strings.clone(node.row.label,allocator)
    result.row.source_file=strings.clone(node.row.source_file,allocator)
    result.row.directory=strings.clone(node.row.directory,allocator)
    result.sort_label=strings.clone(node.sort_label,allocator)
    if node.foreign_file.language!=.Odin { result.foreign_matches=make([dynamic]int,0,len(node.foreign_file.symbols),allocator) }
    result.children=make([dynamic]int,len(node.children),allocator)
    copy(result.children[:],node.children[:])
    result.declarations=make([dynamic]int,len(node.declarations),allocator)
    copy(result.declarations[:],node.declarations[:])
    return result
}

catalog_tree_build_hierarchy :: proc(a:^Editor,cache:^Catalog_Tree_Cache) {
    allocator:=mem.dynamic_arena_allocator(&cache.arena)
    count:=len(a.catalog.entries)
    cache.entry_nodes=make([]int,count,allocator)
    cache.entry_matches=make([]bool,count,allocator)
    cache.leaf_keys=make([]string,count,allocator)
    nodes,project_index,dependencies_index,_:=build_catalog_tree_nodes(a,nil,false,entry_nodes=cache.entry_nodes)
    cache.nodes=make([dynamic]Catalog_Tree_Node,len(nodes),allocator)
    cache.paths=make(map[string]int,len(nodes),allocator)
    cache.entries_by_key=make(map[string]int,count,allocator)
    cache.next_entry_with_key=make([]int,count,allocator)
    for node,index in nodes {
        cache.nodes[index]=catalog_tree_copy_node(node,allocator)
        cache.paths[cache.nodes[index].row.key]=index
    }
    for _,index in cache.nodes { catalog_tree_sort_children(&cache.nodes,index,a.catalog) }
    for index:=count-1; index>=0; index-=1 {
        _,first,_,_:=map_entry(&cache.entries_by_key,a.catalog.entries[index].key)
        cache.next_entry_with_key[index]=first^
        first^=index+1
    }
    cache.project_index=project_index; cache.dependencies_index=dependencies_index
    cache.hierarchy_valid=true; cache.hierarchy_builds+=1
}

catalog_tree_project_matches :: proc(a:^Editor,cache:^Catalog_Tree_Cache,filtering:bool) {
    for &node in cache.nodes {
        node.visible=node.physical && !filtering
        if node.row.kind==.File && e.markdown_path(node.row.label) {
            node.visible=!filtering || markdown_tree_matches(a,node.row.label)
        }
        node.first_match=0; node.visible_count=0
    }
    foreign_tree_project(a,cache,filtering)
    mem.zero_slice(cache.entry_matches)
    for entry in cache.matches {
        cache.entry_matches[entry]=true
        index:=cache.entry_nodes[entry]-1
        if index<0 { continue }
        node:=&cache.nodes[index]
        node.visible=true
        if cache.catalog.entries[entry].kind==.Package { continue }
        if node.first_match==0 { node.first_match=entry+1 }
        node.visible_count+=1
    }
    for index:=len(cache.nodes)-1; index>=0; index-=1 {
        node:=&cache.nodes[index]
        if node.visible && node.parent>=0 {
            cache.nodes[node.parent].visible=true
            cache.nodes[node.parent].visible_count+=1
        }
    }
    cache.filtering=filtering; cache.projection_valid=true; cache.rows_valid=false
}

catalog_tree_target :: proc(cache:^Catalog_Tree_Cache,selection:View_Selection) -> (node,entry:int) {
    node,entry=-1,-1
    if selection.entry_key!="" {
        index:=cache.entries_by_key[selection.entry_key]-1
        for index>=0 {
            source:=cache.catalog.entries[index].source
            if source.file==selection.entry_source.file && source.offset==selection.entry_source.offset {
                entry=index; node=cache.entry_nodes[index]-1
                break
            }
            index=cache.next_entry_with_key[index]-1
        }
    }
    if selection.kind==.Container && selection.path!="" {
        key:=catalog_tree_path_key(selection.container_kind,selection.path)
        if index,ok:=cache.paths[key]; ok { node=index } else { node=-1 }
    }
    return
}

// Files opened directly can be outside the catalog. Merge just their ancestor
// chain, and only expose these added nodes while that target is revealed.
catalog_tree_add_reveal_path :: proc(a:^Editor,cache:^Catalog_Tree_Cache,reveal:View_Selection) -> int {
    extra,project,dependencies,_:=build_catalog_tree_nodes(a,nil,true,reveal)
    if len(extra)==0 { return -1 }
    indices:=make([]int,len(extra),context.temp_allocator)
    allocator:=mem.dynamic_arena_allocator(&cache.arena)
    for node,index in extra {
        if existing,ok:=cache.paths[node.row.key]; ok { indices[index]=existing; continue }
        merged:=catalog_tree_copy_node(node,allocator)
        clear(&merged.children)
        if node.parent>=0 { merged.parent=indices[node.parent] }
        target:=len(cache.nodes)
        indices[index]=target
        append(&cache.nodes,merged)
        cache.paths[merged.row.key]=target
        if merged.parent>=0 {
            append(&cache.nodes[merged.parent].children,target)
            catalog_tree_sort_children(&cache.nodes,merged.parent,a.catalog)
        }
    }
    if project>=0 { cache.project_index=indices[project] }
    if dependencies>=0 { cache.dependencies_index=indices[dependencies] }
    target,_:=catalog_tree_target(cache,reveal)
    return target
}

catalog_tree_mark_reveal :: proc(cache:^Catalog_Tree_Cache,node:int,shown:bool) {
    if node<0 { return }
    cache.nodes[node].revealed=shown
    for parent:=cache.nodes[node].parent; parent>=0; parent=cache.nodes[parent].parent {
        cache.nodes[parent].revealed=shown
        cache.nodes[parent].revealed_children=shown
    }
}

catalog_tree_reveal_target :: proc(a:^Editor,cache:^Catalog_Tree_Cache,reveal:View_Selection) -> int {
    target,entry:=catalog_tree_target(cache,reveal)
    if a.catalog==nil && target>=0 && !cache.nodes[target].physical { target= -1 }
    if a.catalog!=nil && target<0 && reveal.kind==.Container && reveal.path!="" && !e.git_ignored(a.catalog.git_ignore,reveal.path) {
        target=catalog_tree_add_reveal_path(a,cache,reveal)
    }
    overlay_node,overlay_entry:int=-1,-1
    if target>=0 {
        node:=&cache.nodes[target]
        if !node.visible { overlay_node=target }
        if entry>=0 && cache.entry_nodes[entry]==target+1 {
            if cache.catalog.entries[entry].kind==.Package {
                if node.row.entry_index<0 { overlay_entry=entry }
            } else if !cache.entry_matches[entry] {
                overlay_entry=entry
            }
        }
    }
    if cache.reveal_node!=overlay_node || cache.reveal_entry!=overlay_entry {
        catalog_tree_mark_reveal(cache,cache.reveal_node,false)
        catalog_tree_mark_reveal(cache,overlay_node,true)
        cache.reveal_node=overlay_node; cache.reveal_entry=overlay_entry
        cache.rows_valid=false
    }
    if target>=0 && (reveal.kind==.Container || entry>=0 && cache.catalog.entries[entry].kind==.Package) {
        return cache.nodes[target].parent
    }
    return target
}

catalog_tree_cached_row :: proc(cache:^Catalog_Tree_Cache,index,depth:int,expanded:^Catalog_Tree_Expansion) -> Catalog_Tree_Row {
    node:=&cache.nodes[index]
    row:=node.row; row.depth=depth
    extra:=cache.reveal_entry
    has_extra:=extra>=0 && cache.entry_nodes[extra]==index+1
    extra_leaf:=has_extra && cache.catalog.entries[extra].kind!=.Package
    row.has_children=node.visible_count>0 || node.revealed_children || extra_leaf || (node.preview_pending && row.exclusion==.None)
    row.expanded=row.has_children && catalog_tree_branch_open(node,expanded.states,cache.filtering)
    if row.kind==.File {
        if cache.filtering || !node.physical {
            row.entry_index=node.first_match-1
            if row.entry_index<0 && extra_leaf { row.entry_index=extra }
        }
    } else if has_extra && !extra_leaf {
        row.entry_index=extra
    }
    return row
}

catalog_tree_append_children :: proc(cache:^Catalog_Tree_Cache,index:int,row:Catalog_Tree_Row,expanded:^Catalog_Tree_Expansion,rows:^[dynamic]Catalog_Tree_Row) {
    node:=&cache.nodes[index]
    for child in node.children {
        if !cache.nodes[child].visible && !cache.nodes[child].revealed { continue }
        child_row:=catalog_tree_cached_row(cache,child,row.depth+1,expanded)
        append(rows,child_row)
        if child_row.expanded { catalog_tree_append_children(cache,child,child_row,expanded,rows) }
    }
    allocator:=mem.dynamic_arena_allocator(&cache.arena)
    append_foreign_tree_rows(node,row,cache.catalog,rows)
    for entry in node.declarations {
        if !cache.entry_matches[entry] && entry!=cache.reveal_entry { continue }
        leaf:=catalog_tree_declaration_row(row,cache.catalog,entry,allocator,cache.leaf_keys[entry])
        cache.leaf_keys[entry]=leaf.key
        append(rows,leaf)
    }
}

catalog_tree_splice_branch :: proc(cache:^Catalog_Tree_Cache,expanded:^Catalog_Tree_Expansion,key:string) {
    node,exists:=cache.paths[key]
    if !exists { return }
    for before,index in cache.rows {
        if before.key!=key { continue }
        after:=catalog_tree_cached_row(cache,node,before.depth,expanded)
        if before.expanded==after.expanded { return }
        cache.rows[index]=after
        first,last:=index+1,index+1
        for last<len(cache.rows) && cache.rows[last].depth>before.depth { last+=1 }
        inserted:=make([dynamic]Catalog_Tree_Row,context.temp_allocator)
        if after.expanded { catalog_tree_append_children(cache,node,after,expanded,&inserted) }
        old_length:=len(cache.rows)
        new_length:=old_length+len(inserted)-(last-first)
        if new_length>old_length { non_zero_resize(&cache.rows,new_length) }
        copy(cache.rows[first+len(inserted):new_length],cache.rows[last:old_length])
        copy(cache.rows[first:first+len(inserted)],inserted[:])
        if new_length<old_length { resize(&cache.rows,new_length) }
        cache.row_builds+=1
        return
    }
}

cached_catalog_tree :: proc(a:^Editor,expansion:^Catalog_Tree_Expansion,filtering:bool,reveal:View_Selection={},expand_reveal:^Catalog_Tree_Expansion=nil) -> [dynamic]Catalog_Tree_Row {
    _=cached_catalog_matches(a)
    cache:=&a.catalog_tree_cache
    if a.catalog==nil {
        if a.index_job==nil || a.root=="" { return cache.rows }
        initialize_catalog_tree_cache(cache)
        explorer_preview_update(a,cache,filtering)
    } else {
        if !cache.hierarchy_valid { catalog_tree_build_hierarchy(a,cache) }
        if !cache.projection_valid || cache.filtering!=filtering { catalog_tree_project_matches(a,cache,filtering) }
    }
    reveal_parent:=catalog_tree_reveal_target(a,cache,reveal)
    expanded:=expand_reveal if expand_reveal!=nil else expansion
    if cache.expansion!=expanded { cache.rows_valid=false }
    if cache.rows_valid && cache.expansion_revision!=expanded.revision {
        if expanded.revision==cache.expansion_revision+1 && expanded.changed_key!="" {
            catalog_tree_splice_branch(cache,expanded,expanded.changed_key)
        } else {
            cache.rows_valid=false
        }
    }
    if expand_reveal!=nil {
        // Open ancestors from the root down. Once a parent is spliced in, the
        // next branch is present even if it was hidden when the request arrived.
        ancestors:=make([dynamic]int,context.temp_allocator)
        for index:=reveal_parent; index>=0; index=cache.nodes[index].parent { append(&ancestors,index) }
        for i:=len(ancestors)-1; i>=0; i-=1 {
            key:=cache.nodes[ancestors[i]].row.key
            revision:=expanded.revision
            set_catalog_tree_expansion(expanded,key,true)
            if cache.rows_valid && expanded.revision!=revision { catalog_tree_splice_branch(cache,expanded,key) }
        }
    }
    if !cache.rows_valid {
        clear(&cache.rows)
        for root in ([2]int{cache.project_index,cache.dependencies_index}) {
            if root<0 || !cache.nodes[root].visible && !cache.nodes[root].revealed { continue }
            row:=catalog_tree_cached_row(cache,root,0,expanded)
            append(&cache.rows,row)
            if row.expanded { catalog_tree_append_children(cache,root,row,expanded,&cache.rows) }
        }
        cache.rows_valid=true; cache.row_builds+=1
    }
    if a.catalog==nil { explorer_preview_request(a,cache) }
    cache.expansion=expanded; cache.expansion_revision=expanded.revision
    return cache.rows
}

catalog_tree_workspace_parent :: proc(a:^Editor,workspace:View_Selection) -> int {
    cache:=&a.catalog_tree_cache
    if workspace.kind==.None || !cache.hierarchy_valid { return -1 }
    node,entry:=catalog_tree_target(cache,workspace)
    if node<0 || !cache.nodes[node].visible && !cache.nodes[node].revealed { return -1 }
    if workspace.kind==.Container { return cache.nodes[node].parent }
    if entry<0 { return -1 }
    if cache.catalog.entries[entry].kind==.Package {
        if cache.nodes[node].row.entry_index==entry || cache.reveal_entry==entry { return cache.nodes[node].parent }
        return -1
    }
    if cache.entry_matches[entry] || cache.reveal_entry==entry { return node }
    return -1
}

catalog_tree_collapsed_workspace_key :: proc(a:^Editor,workspace:View_Selection,expanded:map[string]bool,filtering:bool) -> string {
    nodes:=a.catalog_tree_cache.nodes
    key:=""
    // A collapsed parent closer to the root hides all branches below it.
    for index:=catalog_tree_workspace_parent(a,workspace); index>=0; index=nodes[index].parent {
        node:=&nodes[index]
        if !catalog_tree_branch_open(node,expanded,filtering) { key=node.row.key }
    }
    return key
}
