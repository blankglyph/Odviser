package acceptance

import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import "core:thread"
import e "../src/engine"

@test
linker_script_scopes_and_cached_odin_bindings :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=e.absolute_path("tests/fixtures/foreign_ld")
    cache:=e.index_cache_path(test_root(t,"ld-cache"))
    for warm in ([]bool{false,true}) {
        store:e.Syntax_Store; defer e.destroy_syntax_store(&store)
        testing.expect_value(t,os.exists(cache),warm)
        job:=e.start_job(.Index,root,{},cache_path=cache,syntax_store=&store,index_asm=true,index_ld=true)
        defer e.destroy_job(job)
        thread.join(job.worker)
        c:=&job.catalog; index:=c.ld_index
        src:=e.ld_source(c,e.join_path(root,"link/layout.ld"))
        if !testing.expect(t,src!=nil && !src.partial && !c.syntax_stale) { return }
        testing.expect_value(t,len(index.definitions),4)
        testing.expect_value(t,len(index.bindings),2)
        testing.expect_value(t,len(src.symbols),9)
        testing.expect(t,"." not_in index.definitions && "fake" not_in index.definitions && "bogus" not_in index.definitions)
        for i in src.symbols {
            s:=&index.symbols[i]
            loc:=s.source
            testing.expect(t,src.text[loc.offset:loc.end_offset]==s.name)
            if s.name=="__end" || s.name=="__start" {
                testing.expect(t,s.parent==3 && len(s.bindings)==1)
            }
        }
        for want in ([]struct{token:string,line:int}{
            {"boot_init",4},{"ROM);",5},{"ROM :",5},{"code\n",8},{"__end -",16},{"__start;",14},
            {".text) +",12},{"total;",18},{"total <",18},{"ROM),",5},
        }) {
            at:=strings.index(src.text,want.token)
            target,ok:=src.links[at]
            if !testing.expectf(t,ok,"No link at %s",want.token) { continue }
            loc:=e.ld_target_location(c,target)
            testing.expectf(t,loc.line==want.line,"Wrong target for %s: %v",want.token,loc)
            testing.expect(t,(target.language==.Odin)==(want.token=="boot_init"))
        }
        for token in ([]string{"fake","hidden",".text .text.*","bogus"}) {
            testing.expect(t,strings.index(src.text,token) not_in src.links)
        }
        early:=e.asm_source(c,e.join_path(root,"early.asm"))
        if !testing.expect(t,early!=nil) { return }
        for token in ([]string{"__start,","__end]","__start\n"}) {
            target:=early.links[strings.index(early.text,token)].linker_symbol
            testing.expect(t,target!=nil && strings.has_prefix(token,target.name))
        }
    }
}

@test
linker_script_duplicate_names_and_exclusions :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"ld-scopes")
    for path in ([]string{"a.ld","b.ld","omit.ld","demo_test.ld"}) {
        text:="ENTRY(top)\r\nSECTIONS {\r\n\t.text : { top = .; }\r\n  value = top;\r\n}\r\n"
        testing.expect(t,os.write_entire_file(e.join_path(root,path),text)==nil)
    }
    testing.expect(t,os.write_entire_file(e.join_path(root,"early.asm"),"extern top\nlea rax, [top]\n")==nil)
    cfg:=e.Config{}
    cfg.exclusions.paths=[]string{"omit.ld"}; cfg.exclusions.tests=true
    job:=e.start_job(.Index,root,cfg,index_ld=true,index_asm=true); defer e.destroy_job(job)
    thread.join(job.worker)
    c:=&job.catalog
    if !testing.expect(t,c.ld_index!=nil && len(c.ld_index.files)==2) { return }
    testing.expect_value(t,len(c.ld_index.definitions["top"]),2)
    for path,src in c.ld_index.files {
        for at in ([]int{strings.index(src.text,"top)"),strings.index(src.text,"top;")}) {
            target,ok:=src.links[at]
            if !testing.expect(t,ok) { continue }
            loc:=e.ld_target_location(c,target)
            testing.expect(t,loc.file==path && loc.line==3 && loc.column==12 && src.text[loc.offset:loc.end_offset]=="top")
        }
    }
    early:=e.asm_source(c,e.join_path(root,"early.asm"))
    testing.expect(t,early!=nil && len(early.links)==0)
}

@test
linker_entry_requires_an_export_and_preserves_competing_targets :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"ld-exports")
    testing.expect(t,os.write_entire_file(e.join_path(root,"main.odin"),`package sample
local :: proc() {}
@(export)
boot :: proc "c" () {}
`)==nil)
    testing.expect(t,os.write_entire_file(e.join_path(root,"a.asm"),"global boot, data\nboot: ret\nlocal: ret\nsection .data\ndata: db 0\n")==nil)
    testing.expect(t,os.write_entire_file(e.join_path(root,"a.ld"),"ENTRY(boot)\n")==nil)
    testing.expect(t,os.write_entire_file(e.join_path(root,"b.ld"),"ENTRY(local)\nINCLUDE other.ld\n")==nil)
    testing.expect(t,os.write_entire_file(e.join_path(root,"c.ld"),"ENTRY(data)\n/* unfinished")==nil)
    job:=e.start_job(.Index,root,{},index_asm=true,index_ld=true); defer e.destroy_job(job)
    thread.join(job.worker)
    c:=&job.catalog
    if !testing.expect(t,c.ld_index!=nil && len(c.ld_index.symbols)==3) { return }
    boot:=c.ld_index.symbols[0]
    if !testing.expect_value(t,len(boot.candidates),2) { return }
    testing.expect(t,boot.candidates[0].language==.ASM && boot.candidates[1].language==.Odin)
    src:=e.ld_source(c,boot.source.file)
    choice,ok:=src.links[boot.source.offset]
    testing.expect(t,ok && choice.language==.LD && e.ld_target_location(c,choice)==boot.source)
    for s in c.ld_index.symbols[1:] {
        file:=e.ld_source(c,s.source.file)
        testing.expect(t,len(s.candidates)==0 && len(file.links)==0 && file.partial)
    }
}
