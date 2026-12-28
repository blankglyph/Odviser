package acceptance

import "core:mem"
import "core:os"
import "core:testing"
import e "../src/engine"

@test
git_ignore_opened_under_ignored_parent :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    repo:=e.canonical_path(test_root(t,"ignored-parent"))
    catalog:=e.Catalog{root=repo}
    inputs:=e.C_Inputs{catalog=&catalog}
    probes:=e.c_probes(&inputs)
    git:=e.c_tool(&probes,"git")
    if git=="" { return }
    ok:bool
    _=e.c_probe(&probes,git,{"init","-q","--template=",repo},success=&ok)
    if !testing.expect(t,ok) { return }
    root:=e.join_path(repo,"out","project")
    testing.expect(t,os.make_directory_all(e.join_path(root,"generated"))==nil)
    cache_test_write(t,root,".gitignore","generated/\n*.gen.odin\n!keep.gen.odin\n")
    for name in ([]string{"main.odin","generated/auto.odin","skip.gen.odin","keep.gen.odin"}) {
        cache_test_write(t,root,name,"package sample\n")
    }
    // Git may reject the path prefix, collapse it to "./", or list
    // individual files. The project's own rules apply in all three.
    for rule in ([]string{"out/\n","out/project/\n","elsewhere/\n"}) {
        cache_test_write(t,repo,".gitignore",rule)
        c:=e.build_catalog(root,&e.Config{})
        testing.expect(t,!c.git_ignore.unavailable)
        testing.expect(t,e.git_ignored(c.git_ignore,e.join_path(root,"generated","auto.odin")))
        testing.expect(t,e.git_ignored(c.git_ignore,e.join_path(root,"skip.gen.odin")))
        testing.expect(t,!e.git_ignored(c.git_ignore,e.join_path(root,"keep.gen.odin")))
        testing.expect_value(t,c.file_count,2)
        testing.expect(t,!os.exists(e.join_path(root,".git")))
    }
}
