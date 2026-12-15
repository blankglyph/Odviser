package main

import "core:path/filepath"
import "core:strings"
import e "../engine"

// Foreign leaves borrow indices from the language snapshot. They never
// address Catalog.entries, which is reserved for Odin and its projections.
Foreign_Tree_File :: struct {
    language:Source_Language,
    symbols:[]int,
    inconsistent:bool,
}

foreign_tree_symbol :: proc(c:^e.Catalog,language:Source_Language,i:int) -> Source_Definition {
    if language==.LD { return ld_source_definition(&c.ld_index.symbols[i]) }
    if language==.ASM { return asm_source_definition(&c.asm_index.labels[i]) }
    return c_source_definition(&c.c_index.functions[i])
}

foreign_tree_kind :: proc(c:^e.Catalog,language:Source_Language,i:int) -> e.Catalog_Kind {
    if language==.LD { return ld_catalog_kind(c.ld_index.symbols[i].kind) }
    if language==.ASM && !c.asm_index.labels[i].code { return .Global }
    return .Procedure
}

foreign_tree_matches :: proc(a:^Editor,path:string,src:Foreign_Tree_File,filtering:bool,rows:^[dynamic]int) -> bool {
    if src.inconsistent { return !filtering }
    if a.favorite_only || a.filter_tag.length!=0 { return false }
    context.allocator=context.temp_allocator
    query:=text_get(&a.query)
    prefix:="ASM" if src.language==.ASM else "LD" if src.language==.LD else "C"
    if !e.fuzzy_match(text_get(&a.filter_package),prefix) { return false }
    file_match:=query!="" && e.fuzzy_match(query,filepath.base(path))
    for i in src.symbols {
        if foreign_tree_kind(a.catalog,src.language,i) in a.hidden_catalog_kinds { continue }
        d:=foreign_tree_symbol(a.catalog,src.language,i)
        if query=="" || file_match || e.fuzzy_match(query,e.cat(prefix,".",d.name)) { append(rows,i) }
    }
    return !filtering || file_match || len(rows)>0
}

foreign_tree_nodes :: proc(a:^Editor,nodes:^[dynamic]Catalog_Tree_Node,indices:^map[string]int,project,dependencies:^int,root:string,filtering,complete:bool) {
    add_file :: proc(a:^Editor,nodes:^[dynamic]Catalog_Tree_Node,indices:^map[string]int,project,dependencies:^int,root:string,filtering,complete:bool,path:string,src:Foreign_Tree_File) {
        if !a.include_tests && (e.source_is_test(path,root,a.catalog.test_scope) || strings.has_suffix(filepath.stem(path),"_test")) { return }
        symbols:[dynamic]int
        if !complete && !foreign_tree_matches(a,path,src,filtering,&symbols) { return }
        parent:=catalog_tree_add_package_path(a,nodes,indices,project,dependencies,root,filepath.dir(path),true)
        file:=catalog_tree_add_node(nodes,indices,parent,{kind=.File,key=catalog_tree_path_key(.File,path),
            label=filepath.base(path),source_file=path,entry_index= -1})
        nodes^[file].foreign_file=src
        nodes^[file].foreign_matches=symbols
    }
    if idx:=a.catalog.c_index; idx!=nil {
        for path,src in idx.navigation.files {
            add_file(a,nodes,indices,project,dependencies,root,filtering,complete,path,{.C,src.functions[:],src.inconsistent})
        }
    }
    if idx:=a.catalog.ld_index; idx!=nil {
        for path,src in idx.files {
            add_file(a,nodes,indices,project,dependencies,root,filtering,complete,path,{.LD,src.symbols[:],false})
        }
    }
    if idx:=a.catalog.asm_index; idx!=nil {
        for path,src in idx.files {
            add_file(a,nodes,indices,project,dependencies,root,filtering,complete,path,{.ASM,src.labels[:],false})
        }
    }
}

foreign_tree_project :: proc(a:^Editor,cache:^Catalog_Tree_Cache,filtering:bool) {
    cache.foreign_count=0
    if a.catalog.c_index==nil && a.catalog.asm_index==nil && a.catalog.ld_index==nil { return }
    for &node in cache.nodes {
        if node.foreign_file.language==.Odin { continue }
        clear(&node.foreign_matches)
        node.visible=foreign_tree_matches(a,node.row.source_file,node.foreign_file,filtering,&node.foreign_matches)
        node.visible_children=len(node.foreign_matches)>0
        cache.foreign_count+=len(node.foreign_matches)
    }
}

append_foreign_tree_rows :: proc(node:^Catalog_Tree_Node,parent:Catalog_Tree_Row,c:^e.Catalog,rows:^[dynamic]Catalog_Tree_Row) {
    for i in node.foreign_matches {
        d:=foreign_tree_symbol(c,node.foreign_file.language,i)
        append(rows,Catalog_Tree_Row{kind=.Declaration,key=d.key,label=d.name,depth=parent.depth+1,
            source_file=d.source.file,language=d.language,foreign_index=i,entry_index= -1})
    }
}

foreign_tree_destination :: proc(a:^Editor,selection:View_Selection) -> (Source_Definition,bool) {
    if selection.kind!=.Container || selection.source.file=="" || selection.name=="" { return {},false }
    if src:=e.ld_source(a.catalog,selection.path); src!=nil {
        for i in src.symbols {
            s:=&a.catalog.ld_index.symbols[i]
            if s.source==selection.source && s.name==selection.name { return ld_source_definition(s),true }
        }
    } else if src:=e.asm_source(a.catalog,selection.path); src!=nil {
        for i in src.labels {
            label:=&a.catalog.asm_index.labels[i]
            if label.source==selection.source && label.name==selection.name { return asm_source_definition(label),true }
        }
    } else if src:=e.c_source(a.catalog,selection.path); src!=nil && !src.inconsistent {
        for i in src.functions {
            f:=&a.catalog.c_index.functions[i]
            if f.identifier==selection.source && f.name==selection.name { return c_source_definition(f),true }
        }
    }
    return {},false
}
