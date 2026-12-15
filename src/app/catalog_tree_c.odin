package main

import "core:path/filepath"
import "core:strings"
import e "../engine"

// C declarations are leaves of ordinary file rows. Their indices never
// address Catalog.entries, which is reserved for Odin and its projections.
c_tree_matches :: proc(a:^Editor,src:^e.C_Source,filtering:bool,rows:^[dynamic]int) -> bool {
    if src.inconsistent { return !filtering }
    if a.favorite_only || a.filter_tag.length!=0 || .Procedure in a.hidden_catalog_kinds { return false }
    context.allocator=context.temp_allocator
    filename:=filepath.base(src.path)
    query:=text_get(&a.query)
    if !e.fuzzy_match(text_get(&a.filter_package),"C") { return false }
    file_match:=query!="" && e.fuzzy_match(query,filename)
    for i in src.functions {
        f:=&a.catalog.c_index.functions[i]
        if query=="" || file_match || e.fuzzy_match(query,e.cat("C.",f.name)) { append(rows,i) }
    }
    return !filtering || file_match || len(rows)>0
}

c_tree_nodes :: proc(a:^Editor,nodes:^[dynamic]Catalog_Tree_Node,indices:^map[string]int,project,dependencies:^int,root:string,filtering,complete:bool) {
    if a.catalog.c_index==nil { return }
    for path,src in a.catalog.c_index.navigation.files {
        if !a.include_tests && (e.source_is_test(path,root,a.catalog.test_scope) || strings.has_suffix(filepath.stem(path),"_test")) { continue }
        functions:[dynamic]int
        if !complete && !c_tree_matches(a,src,filtering,&functions) { continue }
        parent:=catalog_tree_add_package_path(a,nodes,indices,project,dependencies,root,filepath.dir(path),true)
        file:=catalog_tree_add_node(nodes,indices,parent,{kind=.File,key=catalog_tree_path_key(.File,path),
            label=filepath.base(path),source_file=path,entry_index= -1})
        nodes^[file].c_file=src
        nodes^[file].c_functions=functions
    }
}

c_tree_project :: proc(a:^Editor,cache:^Catalog_Tree_Cache,filtering:bool) {
    cache.c_count=0
    if a.catalog.c_index==nil { return }
    for &node in cache.nodes {
        if node.c_file==nil { continue }
        clear(&node.c_functions)
        node.visible=c_tree_matches(a,node.c_file,filtering,&node.c_functions)
        node.visible_children=len(node.c_functions)>0
        cache.c_count+=len(node.c_functions)
    }
}

append_c_tree_rows :: proc(node:^Catalog_Tree_Node,parent:Catalog_Tree_Row,c:^e.Catalog,rows:^[dynamic]Catalog_Tree_Row) {
    for i in node.c_functions {
        f:=&c.c_index.functions[i]
        append(rows,Catalog_Tree_Row{kind=.Declaration,key=f.key,label=f.name,depth=parent.depth+1,
            source_file=f.identifier.file,c_function=i+1,entry_index= -1})
    }
}

c_tree_destination :: proc(a:^Editor,selection:View_Selection) -> (Source_Definition,bool) {
    if selection.kind!=.Container || selection.source.file=="" || selection.name=="" { return {},false }
    if src:=e.c_source(a.catalog,selection.path); src!=nil && !src.inconsistent {
        for i in src.functions {
            f:=&a.catalog.c_index.functions[i]
            if f.identifier==selection.source && f.name==selection.name { return c_source_definition(f),true }
        }
    }
    return {},false
}
