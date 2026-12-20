#+feature dynamic-literals
package acceptance

import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import e "../src/engine"

// Odin-only distributions have no libclang dependency. Set the define on
// C-enabled CI to make absence of the optional library a hard failure.
require_c_scan :: proc(t:^testing.T,index:^e.C_Index) -> bool {
    if index.compiler!="" { return true }
    testing.expectf(t,len(index.diagnostics)>0 && strings.contains(index.diagnostics[0].message,"libclang") &&
        !#config(ODVISER_REQUIRE_LIBCLANG,false),"Missing libclang or missing fixture: %v",index.diagnostics[:])
    return false
}

@test
foreign_c_bidirectional_calls_and_cache :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=e.absolute_path("tests/fixtures/foreign_c")
    cache:=e.index_cache_path(test_root(t,"foreign-c-cache"))
    cold:=e.build_catalog(root,&e.Config{},cache_path=cache)
    warm:e.Catalog; syntax:e.Catalog_Syntax
    e.build_catalog_into(&warm,root,&e.Config{},nil,cache,&syntax)
    testing.expect(t,warm.syntax_pending && len(syntax.files)==2)
    for &entry in warm.entries {
        if entry.kind==.Foreign {
            testing.expect(t,entry.value==nil && e.call_path_procedure(&entry)==(entry.name!="demo"))
        }
    }
    e.apply_catalog_syntax(&warm,&syntax)
    if !expect_same_catalog(t,&warm,&cold,"C binding metadata") { return }
    for c in ([2]^e.Catalog{&cold,&warm}) {
        alt:=e.unique_active_catalog_entry(c,e.cat(c.root,"::alternate"))
        if !testing.expect(t,alt!=nil) { return }
        symbol,abi:=e.foreign_effective_link(c,alt)
        testing.expect(t,symbol=="api_run" && abi)
        original:=len(c.relations)
        index:=e.build_c_index(c)
        if !require_c_scan(t,&index) { return }
        testing.expectf(t,!index.incomplete && len(index.units)==2,"%v",index.diagnostics[:])
        testing.expect_value(t,len(c.relations),original)
        testing.expect_value(t,len(index.functions),6)
        testing.expect_value(t,len(index.bindings),3)
        testing.expect(t,len(index.exports)==1 && index.exports[0].symbol=="odin_report" && index.exports[0].c_abi)
        testing.expect_value(t,len(index.calls),8)
        for unit in index.units {
            testing.expect(t,unit.parsed && len(unit.includes)==1 && strings.has_suffix(unit.includes[0],"/api.h"))
        }
        run,step_a,step_b:string
        for f in index.functions {
            if f.name=="api_run" && f.definition { run=f.key }
            if f.name=="step" {
                testing.expect(t,f.internal)
                if strings.has_suffix(f.source.file,"/a/unit.c") { step_a=f.key } else { step_b=f.key }
            }
        }
        testing.expect(t,run!="" && step_a!="" && step_b!="" && step_a!=step_b)
        for binding in index.bindings {
            testing.expect(t,binding.symbol=="api_run" && binding.library=="demo" && len(binding.paths)==1 && binding.paths[0]=="unit.o")
            testing.expect(t,len(binding.declarations)==1 && strings.has_suffix(binding.declarations[0].file,"/api.h"))
            testing.expect(t,binding.target.status==.Resolved && binding.target.key==run)
        }
        seen:map[string]int
        for call in index.calls {
            seen[call.name]+=1
            data,err:=os.read_entire_file(call.source.file,context.allocator)
            if !testing.expect(t,err==nil && call.source.end_offset<=len(data)) { return }
            text:=string(data[call.source.offset:call.source.end_offset])
            testing.expectf(t,strings.has_prefix(text,e.cat(call.name,"(")),"%s vs %s",text,call.name)
            if call.name=="callback" {
                testing.expect(t,call.target.status==.Indirect && call.target.key=="")
                continue
            }
            testing.expectf(t,call.target.status==.Resolved,"%v",call)
            switch call.name {
            case "run","alternate","api":
                testing.expect(t,call.from_key==e.cat(c.root,"::main") && call.binding_key==e.cat(c.root,"::",call.name) && call.target.key==run)
            case "odin_report":
                testing.expect(t,call.from_key==run && call.target.key==e.cat(c.root,"::report") && strings.has_suffix(call.target.source.file,"main.odin"))
            case "api_run": testing.expect(t,call.target.key==run)
            case "step": testing.expect(t,call.target.key==(step_a if call.from_key==run else step_b))
            case: testing.expectf(t,false,"Unexpected call %s",call.name)
            }
        }
        testing.expect(t,seen["odin_report"]==1 && seen["step"]==2 && seen["callback"]==1 && len(seen)==7)
        testing.expect_value(t,len(index.references),4)
    }
}

@test
foreign_c_uncertainty_and_library_selection :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"foreign-c-uncertain")
    cache_test_write(t,root,"main.odin",`package demo
foreign import lib "local.a"
foreign lib {
    pick :: proc(x:i32) -> i32 ---
    wrong :: proc(x:i64) -> i32 ---
    more :: proc(x:i32, y:i32) -> i32 ---
    declared :: proc() ---
    hidden :: proc() ---
    @(link_name=MISSING)
    never :: proc() ---
    alien :: proc "stdcall" () ---
}
foreign {
    direct :: proc() ---
}
plain :: proc "c" () {}
@(export) bad :: proc "c" (x:u64) {}
@(export,link_name="duplicated") one :: proc "c" () {}
@(export,link_name="duplicated") two :: proc "c" () {}
main :: proc() { pick(1); wrong(1); more(1,2); declared(); hidden(); never(); alien(); direct() }
`)
    cache_test_write(t,root,"one.c",`int pick(int x){return x;}
int wrong(int x){return x;}
int more(int x){return x;}
void declared(void);
static void hidden(void){}
void never(void){}
void alien(void){}
void direct(void){}
void plain(void);
void bad(int);
void duplicated(void);
void wrapper(void){plain(); bad(1); duplicated();}
`)
    cache_test_write(t,root,"lib/two.c","int pick(int x){return x+1;}\n")
    c:=e.build_catalog(root,&e.Config{})
    index:=e.build_c_index(&c)
    if !require_c_scan(t,&index) { return }
    testing.expectf(t,!index.incomplete,"%v",index.diagnostics[:])
    want:=map[string]e.C_Status{
        "pick"=.Ambiguous,"wrong"=.Incompatible,"more"=.Incompatible,"declared"=.Declaration_Only,
        "hidden"=.Unknown,"never"=.Unknown,"alien"=.Incompatible,"direct"=.Resolved,
        "plain"=.Declaration_Only,"bad"=.Incompatible,"duplicated"=.Ambiguous,
    }
    for call in index.calls {
        status,exists:=want[call.name]
        testing.expectf(t,exists && status==call.target.status,"Unexpected resolution %v",call)
        if status!=.Resolved { testing.expect(t,call.target.key=="" && call.target.reason!="") }
        if status==.Ambiguous { testing.expect_value(t,len(call.target.candidates),2) }
        delete_key(&want,call.name)
    }
    testing.expectf(t,len(want)==0,"Missing calls %v",want)
    for b in index.bindings {
        if strings.has_suffix(b.key,"::never") { testing.expect_value(t,b.symbol,"") }
    }
    scoped:=e.build_c_index(&c,{library_roots=map[string]string{"lib"="lib"}})
    found:=false
    for b in scoped.bindings { if b.symbol=="pick" {
        found=b.target.status==.Resolved && strings.has_suffix(b.target.source.file,"/lib/two.c")
    } }
    testing.expect(t,found)
}

@test
foreign_c_inputs_and_failures :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"foreign-c-inputs")
    cache_test_write(t,root,"main.odin","package demo\nforeign { api :: proc() --- }\n")
    cache_test_write(t,root,"lib/api.h","void api(void);\n")
    cache_test_write(t,root,"api.c",`#include <api.h>
#if FLAG != 42
#error configuration
#endif
void api(void) {}
`)
    cache_test_write(t,root,"ignored.c","this is a parse error\n")
    cache_test_write(t,root,"excluded.c","void api(void){}\n")
    cache_test_write(t,root,"compile_commands.json",`[
        {"directory":"lib","file":"../api.c","command":"never-run -I '.' -DFLAG=42 -std=c11 -c ../api.c -o output.o"},
        {"directory":".","file":"excluded.c","arguments":["cc","-c","excluded.c"]}
    ]`)
    c:=e.build_catalog(root,&e.Config{exclusions={paths=[]string{"excluded.c"}}})
    index:=e.build_c_index(&c)
    if !require_c_scan(t,&index) { return }
    testing.expectf(t,!index.incomplete && len(index.units)==1 && len(index.bindings)==1 && index.bindings[0].target.status==.Resolved,"%v",index.diagnostics[:])
    testing.expect(t,!os.exists(e.join_path(root,"lib","output.o")))
    cache_test_write(t,root,"compile_commands.json",`[
        {"directory":".","file":"api.c","arguments":["cc","-Ilib","-DFLAG=42","api.c"]},
        {"directory":".","file":"api.c","arguments":["cc","-Ilib","-DFLAG=43","api.c"]},
        {"directory":".","file":"ignored.c","arguments":["cc","-Xclang","-load","bad.so","@flags","ignored.c"]}
    ]`)
    rejected:=e.build_c_index(&c)
    testing.expect(t,rejected.incomplete && len(rejected.units)==0 && len(rejected.diagnostics)>=2)
    cache_test_write(t,root,"compile_commands.json","[]")
    header:=e.build_c_index(&c,{headers=[]string{"lib/api.h"}})
    testing.expect(t,!header.incomplete && len(header.bindings)==1 && header.bindings[0].target.status==.Declaration_Only)
    cache_test_write(t,root,"compile_commands.json",`[{"directory":".","file":"api.c","arguments":["cc","api.c"]}]`)
    failed:=e.build_c_index(&c)
    testing.expect(t,failed.incomplete && len(failed.diagnostics)>0 && len(failed.functions)==0)
    fixed:=e.build_c_index(&c,{include_dirs=[]string{"lib"},defines=[]string{"FLAG=42"},standard="c11"})
    testing.expectf(t,!fixed.incomplete && len(fixed.functions)==2,"%v",fixed.diagnostics[:])
}

@test
foreign_c_automatic_includes :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"foreign-c-search")
    odin:=test_root(t,"foreign-c-odin")
    sdk:=test_root(t,"foreign-c-sdk")
    for dir in ([]string{e.join_path(root,"headers/pkg"),e.join_path(odin,"vendor/dependency/src"),e.join_path(sdk,"include")}) {
        testing.expect(t,os.make_directory_all(dir)==nil)
    }
    cache_test_write(t,root,"main.odin","package demo\n")
    cache_test_write(t,root,"a.c",`#warning keep_this_once
#define API <pkg/odv_api.h>
#include API
int use_api(void) {return local_api();}
`)
    cache_test_write(t,root,"headers/pkg/odv_api.h",`#include <odv_vendor.h>
static int local_api(void) {return SDK_VALUE;}
`)
    cache_test_write(t,odin,"vendor/dependency/src/odv_vendor.h","#include <odv_sdk.h>\n")
    cache_test_write(t,sdk,"include/odv_sdk.h","#define SDK_VALUE 42\n")
    cache_test_write(t,root,"b.c",`#if __has_include(<odv_vendor.h>)
#error include path leaked from a.c
#endif
int other(void) {return 1;}
`)
    config:=e.Config{odin_root=odin}
    append(&config.library_roots,sdk)
    c:=e.build_catalog(root,&config)
    job:e.Job
    index:=e.build_c_index(&c,job=&job)
    if !require_c_scan(t,&index) { return }
    if !testing.expectf(t,!index.incomplete && len(index.units)==2,"%v",index.diagnostics[:]) { return }
    testing.expect(t,len(index.diagnostics)==1 && index.diagnostics[0].warning && strings.contains(index.diagnostics[0].message,"keep_this_once"))
    testing.expect(t,len(index.units[0].arguments)==8 && len(index.units[1].arguments)==2)
    testing.expect(t,len(index.units[0].includes)==1 && strings.has_suffix(index.units[0].includes[0],"/headers/pkg/odv_api.h"))
    testing.expect(t,len(index.navigation.files)==3 && len(index.functions)==3)
    testing.expect(t,len(index.calls)==1 && index.calls[0].target.status==.Resolved)
    testing.expect(t,!os.exists(e.join_path(root,"odviser-c.json")) && !os.exists(e.join_path(root,"compile_commands.json")))
}

@test
foreign_c_external_sdk_flags :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    home:=test_root(t,"foreign-c-flags")
    root:=e.join_path(home,"project")
    testing.expect(t,os.make_directory_all(root)==nil)
    testing.expect(t,os.make_directory_all(e.join_path(home,"external sdk"))==nil)
    cache_test_write(t,home,"external sdk/odv_api.h","#define VALUE 17\n")
    cache_test_write(t,root,"unit.c",`#include <odv_api.h>
#if VALUE != EXPECTED
#error wrong SDK
#endif
int use_sdk(void) {return VALUE;}
`)
    cache_test_write(t,root,"compile_flags.txt","-std=c11\r\n-I\r\n../external sdk\r\n\r\n-DEXPECTED=17\r\n")
    c:=e.build_catalog(root,&e.Config{})
    index:=e.build_c_index(&c)
    if !require_c_scan(t,&index) { return }
    if !testing.expectf(t,!index.incomplete && len(index.units)==1,"%v",index.diagnostics[:]) { return }
    testing.expect(t,index.units[0].parsed && len(index.units[0].includes)==0 && len(index.functions)==1)
    cache_test_write(t,root,"compile_flags.txt","-Xclang\n-load\nplugin.so\n")
    invalid:=e.build_c_index(&c)
    testing.expect(t,invalid.incomplete && len(invalid.units)==0 && len(invalid.diagnostics)>0)
}

@test
foreign_c_ambiguous_and_explicit_includes :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"foreign-c-ambiguous")
    for dir in ([]string{"a","b","build"}) { testing.expect(t,os.make_directory_all(e.join_path(root,dir))==nil) }
    cache_test_write(t,root,"main.odin","package demo\n")
    cache_test_write(t,root,"unit.c","#include <odv_variant.h>\nint test(void) {return VARIANT;}\n")
    cache_test_write(t,root,"a/odv_variant.h","#define VARIANT 1\n")
    cache_test_write(t,root,"b/odv_variant.h","#error wrong variant\n")
    c:=e.build_catalog(root,&e.Config{})
    ambiguous:=e.build_c_index(&c)
    if !require_c_scan(t,&ambiguous) { return }
    testing.expect(t,ambiguous.incomplete && len(ambiguous.diagnostics)==1 && strings.contains(ambiguous.diagnostics[0].message,"multiple matching"))
    configured:=e.build_c_index(&c,{include_dirs=[]string{"a"}})
    testing.expect(t,!configured.incomplete && len(configured.units)==1 && len(configured.units[0].arguments)==4)
    excluded:=e.build_catalog(root,&e.Config{exclusions={paths=[]string{"b"}}})
    selected:=e.build_c_index(&excluded)
    testing.expect(t,!selected.incomplete && len(selected.units)==1 && selected.units[0].parsed)
    missing:=e.build_c_index(&excluded,{include_dirs=[]string{"build"}})
    testing.expect(t,missing.incomplete)
    cache_test_write(t,root,"compile_flags.txt","-Ib\n")
    override:=e.build_c_index(&c,{include_dirs=[]string{"a"}})
    testing.expect(t,!override.incomplete && len(override.units)==1 && override.units[0].parsed)

    cache_test_write(t,root,"build/compile_commands.json",`[{"directory":"build","file":"../unit.c","arguments":["never-run","-I../a","../unit.c"]}]`)
    from_build:=e.build_c_index(&c)
    testing.expect(t,!from_build.incomplete && len(from_build.units)==1 && from_build.units[0].parsed)
    cache_test_write(t,root,"compile_commands.json",`[{"directory":".","file":"unit.c","arguments":["never-run","unit.c"]}]`)
    from_root:=e.build_c_index(&excluded)
    testing.expect(t,from_root.incomplete && len(from_root.units)==1 && len(from_root.units[0].arguments)==2)
    explicit:=e.build_c_index(&c,{database="build/compile_commands.json"})
    testing.expect(t,!explicit.incomplete && len(explicit.units)==1 && explicit.units[0].parsed)
}

@test
foreign_c_missing_header_diagnostics :: proc(t:^testing.T) {
    testing.expect(t,e.c_missing_header("'pkg/a.h' file not found")=="pkg/a.h")
    testing.expect(t,e.c_missing_header(`'a.h' file not found with <angled> include; use "quotes" instead`)=="a.h")
    for message in ([]string{"'../a.h' file not found","'/tmp/a.h' file not found","'dir/../a.h' file not found",
        "'C:\\tmp\\a.h' file not found","'unrelated.txt' file not found","unknown type name 'x'"}) {
        testing.expect(t,e.c_missing_header(message)=="")
    }
}

// Keep the boundary tests available on machines without libclang. Here the
// C side consists entirely of copied index records, as after disposal.
@test
foreign_c_target_and_active_declarations :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"c-targets")
    cache_test_write(t,root,"main.odin",`package demo
foreign {
    run :: proc(x:i32) ---
    when ENABLED { possible :: proc(x:i32) --- }
}
@(export) notify :: proc "c" (x:i32) {}
main :: proc() { run(1); run(2) }
`)
    cache_test_write(t,root,"app_windows.odin",`package demo
foreign { run :: proc(x:i64) --- }
@(export) notify :: proc "c" (x:i64) {}
`)
    c:=e.build_catalog(root,&e.Config{target="linux_amd64"})
    testing.expect(t,e.c_matching_target(c.build_target,"x86_64-unknown-linux-gnu"))
    testing.expect(t,!e.c_matching_target(c.build_target,"x86_64-pc-windows-msvc"))
    testing.expect(t,!e.c_matching_target(c.build_target,"aarch64-unknown-linux-gnu"))
    f:=e.C_Function{key="linux-run",symbol="linux-run",name="run",definition=true,prototype=true,
        c_abi=true,result="void",params=[]string{"i32"},source={file=e.join_path(root,"app.c")}}
    inactive:=f; inactive.unit=1; inactive.symbol="windows-run"; inactive.key=inactive.symbol
    conditional:=f; conditional.name="possible"; conditional.symbol="possible"; conditional.key=conditional.symbol
    declaration:=f; declaration.definition=false; declaration.symbol="notify"; declaration.key="decl"; declaration.name="notify"
    index:=e.C_Index{
        units=[dynamic]e.C_Unit{{pointer_bits=64,matches_target=true},{pointer_bits=64}},
        functions=[dynamic]e.C_Function{inactive,f,conditional,declaration},
        calls=[dynamic]e.C_Call{{symbol="notify",name="notify",from_key=f.key}},
    }
    e.resolve_c_calls(&c,&index,{})
    if !testing.expect(t,len(index.bindings)==2 && len(index.calls)==3) { return }
    testing.expect(t,index.calls[0].target.key==e.cat(c.root,"::notify"))
    testing.expect(t,index.calls[1].target.key==f.key && index.calls[2].target.key==f.key)
    testing.expect(t,index.calls[1].source.offset!=index.calls[2].source.offset)
    for b in index.bindings {
        if b.symbol=="possible" { testing.expect(t,b.target.status==.Unknown && b.target.key=="") }
    }
}
