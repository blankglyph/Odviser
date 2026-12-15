package acceptance

import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import "core:thread"
import e "../src/engine"

@test
foreign_asm_labels_and_bindings :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=e.absolute_path("tests/fixtures/foreign_asm")
    cache:=e.index_cache_path(test_root(t,"asm-cache"))
    for warm in ([]bool{false,true}) {
        store:e.Syntax_Store
        defer e.destroy_syntax_store(&store)
        testing.expect_value(t,os.exists(cache),warm)
        job:=e.start_job(.Index,root,{},cache_path=cache,index_asm=true,syntax_store=&store)
        defer e.destroy_job(job)
        thread.join(job.worker)
        c:=&job.catalog
        if !testing.expect(t,c.asm_index!=nil && c.c_index==nil && !c.syntax_stale) { return }
        index:=c.asm_index
        testing.expect(t,len(index.files)==2 && len(index.bindings)==5)
        for &entry in c.entries {
            if entry.foreign_role!=.Binding { continue }
            sites:=index.bindings[entry.source]
            switch entry.name {
            case "run","api","other":
                if !testing.expect_value(t,len(sites),1) { continue }
                label:=index.labels[sites[0]]
                testing.expect(t,label.name=="api_run" && label.source.line==30 && len(label.bindings)==3)
            case "port_in","halt":
                testing.expect(t,len(sites)==1 && index.labels[sites[0]].name==entry.name)
            case: testing.expectf(t,len(sites)==0,"Unexpected target for %s",entry.name)
            }
        }
        cpu:=e.asm_source(c,e.join_path(root,"arch/cpu.asm"))
        if !testing.expect(t,cpu!=nil && cpu.partial && len(cpu.labels)==8) { return }
        for i in cpu.labels {
            label:=index.labels[i]; loc:=label.source
            id:=cpu.text[loc.offset:loc.end_offset]
            testing.expect(t,id==label.name || id==".done" && strings.has_suffix(label.name,id))
            testing.expect(t,cpu.text[loc.end_offset]==':')
        }
        for want in ([]struct{token,name:string,line:int}{
            {"port_in,","port_in",5},{".done\n.done:","port_in.done",9},{"buffer]","buffer",22},
            {"helper\nport_in","helper",2},{"api_run\nunresolved","api_run",30},
        }) {
            target:=cpu.links[strings.index(cpu.text,want.token)].label
            testing.expectf(t,target!=nil && target.name==want.name && target.source.line==want.line,"Expected %s",want.name)
        }
        local:=cpu.links[strings.last_index(cpu.text,".done\n.done:")].label
        testing.expect(t,local!=nil && local.name=="halt.done" && local.source.line==14)
        testing.expect(t,strings.has_suffix(cpu.links[strings.index(cpu.text,"trap\n")].odin_key,"::handle"))
        for token in ([]string{"rcx","ordinary\n","halt: ;","port_in\"","port_in\nsection","generated","optional:"}) {
            at:=strings.index(cpu.text,token)
            testing.expectf(t,at>=0 && at not_in cpu.links,"Unexpected link for %s",token)
        }
    }
}

@test
foreign_asm_positions_exclusions_and_ambiguity :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"asm-duplicates")
    code:="package sample\nforeign { Foo :: proc \"c\" () --- }\n"
    testing.expect(t,os.write_entire_file(e.join_path(root,"main.odin"),code)==nil)
    for file in ([]string{"a.asm","b.asm","skip.asm","skip_test.asm"}) {
        testing.expect(t,os.write_entire_file(e.join_path(root,file),"GLOBAL Foo\r\n\tFoo: jmp foo\r\nfoo: ret\r\n")==nil)
    }
    config:=e.Config{}
    config.exclusions.tests=true
    config.exclusions.paths=[]string{"skip.asm"}
    job:=e.start_job(.Index,root,config,index_asm=true); defer e.destroy_job(job)
    thread.join(job.worker)
    c:=&job.catalog
    entry:=e.unique_active_catalog_entry(c,e.cat(c.root,"::Foo"))
    if !testing.expect(t,entry!=nil && c.asm_index!=nil) { return }
    testing.expect_value(t,len(c.asm_index.files),2)
    sites:=c.asm_index.bindings[entry.source]
    if !testing.expect_value(t,len(sites),2) { return }
    for i in sites {
        label:=&c.asm_index.labels[i]; loc:=label.source
        src:=e.asm_source(c,loc.file)
        testing.expect(t,loc.offset==13 && loc.end_offset==16 && loc.column==2 && loc.line==2)
        testing.expect(t,len(label.bindings)==0 && src.links[7].label==label)
        testing.expect(t,src.links[22].label!=nil && src.links[22].label.name=="foo")
    }
}
