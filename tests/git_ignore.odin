package acceptance

import "core:mem"
import "core:os"
import "core:slice"
import "core:testing"
import e "../src/engine"

@test
git_ignore_discovery_and_refresh :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    repo:=e.canonical_path(test_root(t,"ignore-discovery"))
    root:=e.join_path(repo,"project")
    c:=e.Catalog{root=repo}
    inputs:=e.C_Inputs{catalog=&c}
    probes:=e.c_probes(&inputs)
    git:=e.c_tool(&probes,"git")
    if git=="" { return }
    _=e.c_probe(&probes,git,{"init","-q","--template=",repo})
    for dir in ([]string{"generated files","generated files2","nested","explicit"}) {
        testing.expect(t,os.make_directory_all(e.join_path(root,dir))==nil)
    }
    cache_test_write(t,repo,".gitignore","/project/generated files/\n*.gen.odin\n*.md\n*.asm\n*.ld\n")
    cache_test_write(t,root,"nested/.gitignore","!keep.gen.odin\nlocal.odin\n")
    cache_test_write(t,root,"main.odin","package sample\nimport \"generated files\"\n")
    for name in ([]string{"tracked.gen.odin","new.gen.odin","nested/local.odin","nested/keep.gen.odin",
                           "generated files/file.odin","generated files2/file.odin","explicit/skip.odin"}) {
        cache_test_write(t,root,name,"package sample\n")
    }
    for name in ([]string{"notes.md","boot.asm","link.ld"}) { cache_test_write(t,root,name,"") }
    _=e.c_probe(&probes,git,{"-C",root,"add","-f","--","tracked.gen.odin"})
    config:=e.Config{exclusions={paths=[]string{"explicit"}}}
    job:=e.Job{collect_markdown=true,index_asm=true,index_ld=true}
    catalog:=e.build_catalog(root,&config,&job)
    testing.expect_value(t,catalog.file_count,4)
    testing.expect(t,!slice.contains(catalog.directories[:],e.canonical_path(e.join_path(root,"generated files"))))
    testing.expect(t,len(job.markdown_paths)==0 && catalog.asm_index==nil && catalog.ld_index==nil)
    testing.expect_value(t,e.count_changed_sources(root,&config,catalog.sources[:]),0)
    signature:=e.index_cache_signature(root,&config)
    config.exclusions.include_git_ignored=true
    testing.expect(t,e.index_cache_signature(root,&config)!=signature)
    testing.expect_value(t,e.count_changed_sources(root,&config,catalog.sources[:]),3)
    included:=e.build_catalog(root,&config)
    testing.expect_value(t,included.file_count,7)
    config.exclusions.include_git_ignored=false
    cache_test_write(t,root,"nested/.gitignore","!keep.gen.odin\n")
    testing.expect_value(t,e.count_changed_sources(root,&config,catalog.sources[:]),1)
}

@test
git_ignore_import_edges :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=e.canonical_path(test_root(t,"ignore-import"))
    seed:=e.Catalog{root=root}
    inputs:=e.C_Inputs{catalog=&seed}
    probes:=e.c_probes(&inputs)
    git:=e.c_tool(&probes,"git")
    if git=="" { return }
    _=e.c_probe(&probes,git,{"init","-q","--template=",root})
    testing.expect(t,os.make_directory_all(e.join_path(root,"lib"))==nil)
    cache_test_write(t,root,".gitignore","lib/api.odin\n")
    cache_test_write(t,root,"main.odin","package demo\nimport \"lib\"\nrun :: proc() { lib.work() }\n")
    cache_test_write(t,root,"lib/api.odin","package lib\nwork :: proc() {}\n")
    cache_test_write(t,root,"lib/README.md","Keep the directory visible to Git.\n")
    _=e.c_probe(&probes,git,{"-C",root,"add","--","lib/README.md"})
    cache:=e.index_cache_path(test_root(t,"ignore-import-cache"))
    // When the only source is ignored the directory still exists, but the
    // import must be broken on fresh builds and on cache hits alike.
    for include in ([]bool{false,true}) {
        config:=e.Config{exclusions={include_git_ignored=include}}
        for cached in ([]bool{false,true}) {
            c:e.Catalog; syntax:e.Catalog_Syntax
            e.build_catalog_into(&c,root,&config,nil,cache,&syntax)
            testing.expect_value(t,c.syntax_pending,cached)
            if c.syntax_pending { e.apply_catalog_syntax(&c,&syntax) }
            graph:=e.relationship_projection(&c,.Import)
            if !testing.expect_value(t,len(graph.links),1) { return }
            testing.expect_value(t,graph.links[0].broken,!include)
            ordinary:=e.relationship_projection(&c,.Import,"",{relationship_filters=e.Relationship_Filter{.Import}})
            testing.expect_value(t,len(ordinary.links),int(include))
        }
    }
    cache_test_write(t,root,"lib/other.odin","package lib\nwork :: proc() {}\n")
    mixed:=e.build_catalog(root,&e.Config{})
    graph:=e.relationship_projection(&mixed,.Import)
    testing.expect(t,len(graph.links)==1 && !graph.links[0].broken)
}
