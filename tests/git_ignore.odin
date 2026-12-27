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
