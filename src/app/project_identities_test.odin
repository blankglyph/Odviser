package main

import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import e "../engine"

@test
portable_identity_preserves_external_and_legacy_declarations :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    base:=test_project_path(t)
    root:=e.join_path(base,"sample")
    other:=e.join_path(base,"deeper","sample")
    external:=e.join_path(base,"sample-library")
    for dir in ([]string{root,other,external}) {
        if !testing.expect(t,os.make_directory_all(dir)==nil) { return }
        source:="package sample\nstart :: proc() {}\n" if dir!=external else "package library\nstart :: proc() {}\n"
        if !testing.expect(t,os.write_entire_file(e.join_path(dir,"code.odin"),source)==nil) { return }
    }
    p:=e.new_project()
    append(&p.config.library_roots,external)
    append(&p.config.loaded_packages,root)
    append(&p.config.collections,e.Collection{"local",root})
    c:=e.build_catalog(root,&p.config)
    local:=e.catalog_entry(&c,e.cat(c.root,"::start"))
    dependency:=e.catalog_entry(&c,e.cat(e.canonical_path(external),"::start"))
    if !testing.expect(t,local!=nil && dependency!=nil) { return }
    // The saved note itself can contain a path and must remain verbatim.
    e.annotation(&p,local.key).notes=e.cat("Local note containing ",local.key)
    e.annotation(&p,dependency.key).notes="External note"
    call_key :: proc(a,b:^e.Catalog_Entry)->string {
        return fmt.aprintf("relationships:path:v1:Between:%s:%s:%d:%s:%s:%d:true:false:false|file-frames",
                           a.key,a.source.file,a.source.offset,b.key,b.source.file,b.source.offset)
    }
    g:=e.Graph{pan={40,60},zoom=.8}
    e.store_layout(&p,call_key(local,dependency),&g)
    e.store_layout(&p,call_key(dependency,local),&g)
    rel,_:=e.relative_path(root,dependency.source.file)
    e.store_layout(&p,fmt.aprintf("body:v13:%s::start:0",rel),&g)
    id:=e.create_graph(&p,"authored",root,"sample")
    append(&p.types,e.Type_Declaration{id=e.new_id(&p),name="LocalType",package_dir=root,package_name="sample"})
    append(&p.generated,e.Generated_Record{path=e.join_path(root,"odviser_generated.odin"),content_hash=42})
    node:=&e.graph_by_id(&p,id).nodes[0]
    node.source=local.source; node.callee=local.key
    // The old writer stored live keys. Load and resave at the original root
    // before copying to a different depth, with the dependency left in place.
    if !testing.expect_value(t,e.write_metadata_file(e.project_path(root),e.snapshot(&p)),"") { return }
    legacy,err:=e.load_project(root)
    if !testing.expect_value(t,err,"") || !testing.expect_value(t,e.save_project(root,&legacy),"") { return }
    data,_:=os.read_entire_file(e.project_path(root),context.allocator)
    if !testing.expect_value(t,e.write_metadata_file(e.project_path(other),data),"") { return }
    loaded,load_err:=e.load_project(other)
    if !testing.expect_value(t,load_err,"") { return }
    fresh:=e.build_catalog(other,&loaded.config)
    new_local:=e.catalog_entry(&fresh,e.cat(fresh.root,"::start"))
    ext:=e.catalog_entry(&fresh,dependency.key)
    if !testing.expect(t,new_local!=nil && ext!=nil) { return }
    testing.expect(t,e.annotation(&loaded,new_local.key).notes==e.cat("Local note containing ",local.key))
    testing.expect(t,e.annotation(&loaded,ext.key).notes=="External note" && len(loaded.annotations)==2)
    testing.expect(t,e.same_path(loaded.config.collections[0].path,other) && e.same_path(loaded.config.loaded_packages[0],other))
    restored:=e.graph_by_id(&loaded,id).nodes[0]
    testing.expect(t,restored.source==new_local.source && restored.callee==new_local.key)
    testing.expect(t,e.graph_by_id(&loaded,id).package_dir=="." && loaded.types[0].package_dir==".")
    testing.expect(t,loaded.generated[0].path=="odviser_generated.odin" && loaded.generated[0].content_hash==42)
    for key in ([]string{call_key(new_local,ext),call_key(ext,new_local),
                         fmt.aprintf("body:v13:%s::start:0",e.projection_file_identity(other,ext.source.file))}) {
        view:e.Graph
        testing.expectf(t,e.apply_layout(&loaded,key,&view) && view.pan==g.pan,"Missing %s",key)
    }
    // An already copied legacy sidecar with an explicit old owner can be
    // recovered even if nobody first saved the original in the new format.
    p.exploration_source=root
    sidecar:=e.join_path(e.metadata_dir(other),"layout.json")
    if !testing.expect_value(t,e.write_metadata_file(sidecar,e.snapshot(&p)),"") { return }
    migrated,message:=load_exploration_workspace(other)
    if !testing.expect_value(t,message,"") { return }
    testing.expect(t,e.annotation(&migrated,new_local.key).notes==e.cat("Local note containing ",local.key))
    testing.expect(t,e.apply_layout(&migrated,call_key(ext,new_local),&g))
    testing.expect(t,e.apply_layout(&migrated,call_key(new_local,ext),&g))
}

@test
project_declarations_and_layouts_follow_copies_and_moves :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    home:=test_project_path(t)
    original:=e.join_path(home,"project")
    copy:=e.join_path(home,"other","project copy")
    moved:=e.join_path(home,"renamed")
    copy_test_project("tests/fixtures/call_paths",original)
    copy_test_project(original,copy)
    open :: proc(root:string)->^Editor {
        a:=path_test_editor(root,ready=false)
        a.tabs.items[0].map_kind=.None; a.explore_only=true; a.project=e.new_project()
        a.selection=make(map[e.Id]bool); a.graph_workspace=a.canvas; a.relation_depth=1
        mem.dynamic_arena_init(&a.session_arena)
        return a
    }
    close :: proc(a:^Editor) {
        path_test_close(a); release_source_state(a); destroy_source_outline(&a.source_outline)
        mem.dynamic_arena_destroy(&a.session_arena)
    }
    // Exercise the editor's actual layout builders, including both endpoint
    // paths, identical names in sibling packages and grouped file frames.
    views :: proc(t:^testing.T,a:^Editor,save:bool) {
        origin:=e.catalog_entry(a.catalog,e.cat(a.catalog.root,"::main"))
        left:=e.catalog_entry(a.catalog,e.cat(a.catalog.root,"/left::finish"))
        if !testing.expect(t,origin!=nil && left!=nil) { return }
        for i in 0..<6 {
            a.view_mode=.Relationships; a.group_by_file=i==2 || i==4
            switch i {
            case 0: a.view_mode=.VisualCode; open_body(a,origin)
            case 1,2: open_overview(a,left.key)
            case 3: open_relations(a,.Call,origin.key)
            case 4:
                if !testing.expect(t,open_call_query(a,{mode=.Between,origin=declaration_view_selection(origin),target=declaration_view_selection(left)})) { return }
            case 5:
                if !testing.expect(t,open_call_query(a,{mode=.Outgoing,origin=declaration_view_selection(left)})) { return }
            }
            if !testing.expect(t,len(a.view.nodes)>0) { return }
            pan:=e.Vec2{112+f32(i),-88}
            position:=e.Vec2{81,92+f32(i)}
            if save {
                a.view.pan=pan; a.view.zoom=.72; a.view.nodes[0].position=position
                store_view(a)
            } else {
                testing.expectf(t,a.view.pan==pan && a.view.zoom==.72 && a.view.nodes[0].position==position,
                                "Lost layout %s",projected_layout_key(a))
            }
            a.viewing=false
        }
    }
    a:=open(original); defer close(a)
    for &entry in a.catalog.entries {
        if !entry.project_source { continue }
        item:=e.annotation(&a.project,entry.key)
        item.notes=entry.name; item.tags="review"; item.favorite=entry.key==e.cat(a.catalog.root,"/left::finish")
    }
    views(t,a,true)
    if !testing.expect(t,len(a.project.layouts)==6) { return }
    a.project.exploration_source="."
    before:=string(e.snapshot(&a.project))
    if !testing.expect_value(t,e.save_exploration_project(original,&a.project),"") { return }
    disk,err:=os.read_entire_file(e.project_path(original),context.allocator)
    if !testing.expect(t,err==nil) { return }
    raw:e.Project
    if !testing.expect(t,json.unmarshal(disk,&raw)==nil) { return }
    for item in raw.annotations { testing.expect(t,strings.has_prefix(item.key,".")) }
    for layout in raw.layouts {
        testing.expectf(t,!strings.contains(layout.key,original) && !strings.contains(layout.key,a.catalog.root),"Absolute layout: %s",layout.key)
    }
    testing.expect(t,string(e.snapshot(&a.project))==before,"Saving must not rewrite active catalog keys")
    if !testing.expect_value(t,e.write_metadata_file(e.project_path(copy),disk),"") { return }
    for root in ([2]string{copy,moved}) {
        if root==moved && !testing.expect(t,os.rename(original,moved)==nil) { return }
        b:=open(root); defer close(b)
        project,message:=load_exploration_workspace(root)
        if !testing.expect_value(t,message,"") { return }
        b.project=project
        nested:=false
        for &entry in b.catalog.entries {
            if !entry.project_source { continue }
            nested=nested || entry.nested_literal
            item:=e.annotation(&b.project,entry.key)
            testing.expectf(t,item.notes==entry.name && item.tags=="review","Lost annotation %s",entry.key)
        }
        testing.expect(t,nested && len(b.project.annotations)==len(raw.annotations))
        b.favorite_only=true; text_set(&b.filter_tag,"review")
        cache:Catalog_Tree_Cache; catalog_tree_collect_matches(b,&cache)
        testing.expect(t,len(cache.matches)==1 && b.catalog.entries[cache.matches[0]].key==e.cat(b.catalog.root,"/left::finish"))
        b.favorite_only=false; text_set(&b.filter_tag,"")
        views(t,b,false)
        if root==copy {
            e.annotation(&b.project,e.cat(b.catalog.root,"/left::finish")).notes="copy only"
            b.project.layouts[0].pan={0,0}
            testing.expect_value(t,e.save_exploration_project(copy,&b.project),"")
            unchanged,_:=os.read_entire_file(e.project_path(original),context.allocator)
            testing.expect(t,string(unchanged)==string(disk))
            testing.expect_value(t,e.annotation(&a.project,e.cat(a.catalog.root,"/left::finish")).notes,"finish")
        }
    }
}
