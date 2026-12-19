package main

import "core:slice"
import "core:strings"
import e "../engine"

// Both index publication and the normal focus scan can supply filenames.
// Own the list independently so a docs-only change can refresh the tree
// without retaining the scan job or replacing a live analysis snapshot.
set_markdown_paths :: proc(a:^Editor,paths:[]string) {
    if slice.equal(a.markdown_paths,paths) { return }
    invalidate_catalog_tree_cache(&a.catalog_tree_cache)
    source_buffer_release(&a.markdown_inventory)
    a.markdown_paths=nil
    if len(paths)==0 { return }
    a.markdown_inventory=source_buffer_new()
    allocator:=source_buffer_allocator(a.markdown_inventory)
    a.markdown_paths=make([]string,len(paths),allocator)
    for path,i in paths { a.markdown_paths[i]=strings.clone(path,allocator) }
}

markdown_tree_matches :: proc(a:^Editor,name:string) -> bool {
    context.allocator=context.temp_allocator
    return !a.favorite_only && a.filter_tag.length==0 && e.fuzzy_match(text_get(&a.filter_package),"Markdown") &&
           e.fuzzy_match(text_get(&a.query),name)
}
