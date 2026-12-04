package acceptance

import "core:testing"
import "core:os"
import "core:fmt"
import "core:mem"
import e "../src/engine"

// Enough files to take the threaded parse and reference paths, which small fixtures skip.
@test
parallel_catalog_indexing_is_complete_and_deterministic :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"parallel-catalog"); main_dir:=e.join_path(root,"app"); lib_dir:=e.join_path(root,"lib")
    _=os.make_directory_all(main_dir); _=os.make_directory_all(lib_dir)
    FILES :: 100
    for i in 0..<FILES {
        caller:=fmt.aprintf("package app\nimport \"../lib\"\nf_%03d :: proc() {{ lib.g_%03d(); f_%03d() }}\n",i,i,(i+1)%FILES)
        callee:=fmt.aprintf("package lib\nG_%03d :: struct {{ value: int }}\ng_%03d :: proc() -> G_%03d {{ return {{}} }}\n",i,i,i)
        testing.expect(t,os.write_entire_file(e.join_path(main_dir,fmt.aprintf("caller_%03d.odin",i)),transmute([]u8)caller)==nil)
        testing.expect(t,os.write_entire_file(e.join_path(lib_dir,fmt.aprintf("callee_%03d.odin",i)),transmute([]u8)callee)==nil)
    }
    config:=e.Config{}
    first:=e.build_catalog(root,&config); second:=e.build_catalog(root,&config)
    testing.expect_value(t,first.file_count,2*FILES)
    testing.expect(t,!first.cancelled && len(first.diagnostics)==0)
    if !testing.expect(t,len(first.entries)==len(second.entries) && len(first.relations)==len(second.relations)) { return }
    for entry,i in first.entries { testing.expect(t,entry.key==second.entries[i].key && entry.kind==second.entries[i].kind && entry.source==second.entries[i].source) }
    for rel,i in first.relations { other:=second.relations[i]; testing.expect(t,rel.from_key==other.from_key && rel.to_key==other.to_key && rel.kind==other.kind && rel.unresolved==other.unresolved && rel.source==other.source) }
    app,lib:=e.canonical_path(main_dir),e.canonical_path(lib_dir)
    for i in 0..<FILES {
        caller:=fmt.aprintf("%s::f_%03d",app,i)
        testing.expect(t,relation_exists(&first,caller,fmt.aprintf("%s::g_%03d",lib,i),.Call),caller)
        testing.expect(t,relation_exists(&first,caller,fmt.aprintf("%s::f_%03d",app,(i+1)%FILES),.Call),caller)
        testing.expect(t,relation_exists(&first,fmt.aprintf("%s::g_%03d",lib,i),fmt.aprintf("%s::G_%03d",lib,i),.Type))
        testing.expect(t,e.catalog_entry(&first,caller)!=nil && e.catalog_entry(&first,caller).file!=nil)
    }
}
