package acceptance

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import e "../src/engine"

// More than two windows of work, with retries and a failed unit between
// successful ones. The shared header has both external and internal linkage.
@test
foreign_c_parallel_order_and_retries :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"foreign-c-parallel")
    testing.expect(t,os.make_directory_all(e.join_path(root,"include"))==nil)
    cache_test_write(t,root,"include/odv_outer.h","#include <odv_inner.h>\n")
    cache_test_write(t,root,"lib/odv_inner.h","#define VALUE 1\n")
    cache_test_write(t,root,"shared.h","int external(int);\nstatic int local(int x) { return external(x); }\n")
    FILES :: 15
    BROKEN :: 7
    for i in 0..<FILES {
        text:="#include <odv_outer.h>\n" if i%3==0 else `#if __has_include(<odv_inner.h>)
#error leaked include
#endif
#define VALUE 2
`
        status:="#error broken\n" if i==BROKEN else "#warning indexed\n"
        cache_test_write(t,root,fmt.aprintf("unit%02d.c",i),e.cat(status,text,
            "#include \"shared.h\"\n",fmt.aprintf("int f%d(void) {{ return local(VALUE); }}\n",i)))
    }
    catalog:=e.build_catalog(root,&e.Config{})
    job:=e.Job{kind=.Index}
    index:=e.build_c_index(&catalog,job=&job)
    if !require_c_scan(t,&index) { return }
    progress:=e.job_index_progress(&job)
    testing.expect(t,progress.stage==.C_Files && progress.completed==FILES && progress.total==FILES)
    if !testing.expectf(t,index.incomplete && len(index.units)==FILES && len(index.diagnostics)==FILES,
                        "Unexpected C diagnostics %v",index.diagnostics[:]) { return }
    if !testing.expect_value(t,len(index.functions),1+2*(FILES-1)) ||
       !testing.expect_value(t,len(index.calls),2*(FILES-1)) { return }
    testing.expect(t,index.functions[0].name=="external" && index.functions[0].unit==0)
    next:=0
    for &unit,i in index.units {
        d:=index.diagnostics[i]
        testing.expect(t,strings.has_suffix(unit.file,fmt.aprintf("unit%02d.c",i)) && d.source.file==unit.file)
        testing.expect(t,unit.parsed==(i!=BROKEN) && d.warning==unit.parsed)
        testing.expect_value(t,len(unit.arguments),6 if i%3==0 else 2)
        testing.expect_value(t,len(unit.includes),3 if i%3==0 else 1)
        if i==BROKEN { continue }
        helper,caller:=&index.functions[next+1],&index.functions[next+2]
        testing.expect(t,helper.internal && helper.unit==i && caller.unit==i)
        call:=&index.calls[next+1]
        testing.expect(t,call.from_key==caller.key && call.target.status==.Resolved && call.target.key==helper.key)
        next+=2
    }
    header:=index.navigation.files[index.functions[0].source.file]
    testing.expect(t,header!=nil && !header.inconsistent && len(header.functions)==2 && len(header.references)==FILES-1)
}

// Stop from inside the first parse. Workers must be able to return their
// results and join even when the indexing thread no longer consumes them.
@test
foreign_c_cancel_during_parse :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    api:=e.Clang_API{parseTranslationUnit=proc "c" (handle:rawptr,file:cstring,args:[^]cstring,count:i32,
                                                  unsaved:rawptr,n,flags:u32) -> rawptr {
        context=runtime.default_context()
        e.stop_job((^e.Job)(handle))
        return nil
    }}
    for width in ([]int{1,4}) {
        job:=e.Job{kind=.Index}
        index:e.C_Index
        inputs:=e.C_Inputs{index=&index,job=&job}
        scan:=e.C_Scan{api=&api,inputs=&inputs}
        slots:=make([]e.C_Parse,width)
        for &slot,i in slots {
            slot={handle=&job,unit=i}
            append(&index.units,e.C_Unit{file="stop.c"})
        }
        testing.expect(t,!e.c_run_parsers(&scan,slots))
        testing.expect(t,e.is_stopping(&job) && job.index_progress.completed==0 && len(index.diagnostics)==0)
    }
}
