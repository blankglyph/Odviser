package acceptance

import "core:testing"
import "core:os"
import "core:fmt"
import "core:mem"
import "core:strings"
import "core:slice"
import "core:time"
import e "../src/engine"

// Every observable part of a catalog, including whether syntax is attached.
expect_same_catalog :: proc(t:^testing.T,actual,expected:^e.Catalog,label:string,loc:=#caller_location) -> bool {
    same:=true
    fail :: proc(t:^testing.T,label,what:string,index:int,loc:=#caller_location) { testing.expectf(t,false,"%s: %s differs at %d",label,what,index,loc=loc) }
    if len(actual.entries)!=len(expected.entries) { testing.expectf(t,false,"%s: %d entries, expected %d",label,len(actual.entries),len(expected.entries),loc=loc); return false }
    for &a,i in actual.entries {
        b:=&expected.entries[i]
        params_same:=len(a.params)==len(b.params) && len(a.results)==len(b.results)
        if params_same { for p,k in a.params { if p.name!=b.params[k].name || p.type_name!=b.params[k].type_name { params_same=false } } }
        if params_same { for p,k in a.results { if p.name!=b.results[k].name || p.type_name!=b.results[k].type_name { params_same=false } } }
        if a.key!=b.key || a.name!=b.name || a.package_name!=b.package_name || a.package_path!=b.package_path || a.signature!=b.signature ||
            a.documentation!=b.documentation || a.members!=b.members || a.restrictions!=b.restrictions || a.kind!=b.kind || a.source!=b.source ||
            a.callable!=b.callable || a.active!=b.active || a.conditional!=b.conditional || a.project_source!=b.project_source || a.test_file!=b.test_file || a.nested_literal!=b.nested_literal || a.foreign_link_name!=b.foreign_link_name || a.foreign_c_abi!=b.foreign_c_abi ||
            a.foreign_role!=b.foreign_role || a.foreign_library!=b.foreign_library || !slice.equal(a.foreign_paths,b.foreign_paths) ||
            !params_same || (a.body==nil)!=(b.body==nil) || (a.value==nil)!=(b.value==nil) || (a.declared_type==nil)!=(b.declared_type==nil) ||
            (a.file==nil)!=(b.file==nil) || a.file!=nil && (a.file.fullpath!=b.file.fullpath || len(a.file.decls)!=len(b.file.decls) || a.file.src!=b.file.src) {
            fail(t,label,fmt.tprintf("entry %s",a.key),i,loc); same=false; break
        }
        if a.value!=nil && b.value!=nil && (a.value.pos.offset!=b.value.pos.offset || a.value.end.offset!=b.value.end.offset) { fail(t,label,"entry value span",i,loc); same=false; break }
    }
    if len(actual.relations)!=len(expected.relations) { testing.expectf(t,false,"%s: %d relations, expected %d",label,len(actual.relations),len(expected.relations),loc=loc); return false }
    for a,i in actual.relations { if a!=expected.relations[i] { fail(t,label,fmt.tprintf("relation %s -> %s",a.from_key,a.to_key),i,loc); same=false; break } }
    if len(actual.diagnostics)!=len(expected.diagnostics) { fail(t,label,"diagnostic count",0,loc); return false }
    for a,i in actual.diagnostics { if a!=expected.diagnostics[i] { fail(t,label,"diagnostic",i,loc); same=false; break } }
    if len(actual.files)!=len(expected.files) || actual.file_count!=expected.file_count { fail(t,label,"file count",0,loc); return false }
    for a,i in actual.files { b:=expected.files[i]; if a.fullpath!=b.fullpath || a.pkg_name!=b.pkg_name || len(a.decls)!=len(b.decls) || len(a.imports)!=len(b.imports) { fail(t,label,"file",i,loc); same=false; break } }
    if len(actual.directories)!=len(expected.directories) { fail(t,label,"directory count",0,loc); return false }
    for a,i in actual.directories { if a!=expected.directories[i] { fail(t,label,"directory",i,loc); same=false; break } }
    if len(actual.sources)!=len(expected.sources) { fail(t,label,"source count",0,loc); return false }
    for a,i in actual.sources { b:=expected.sources[i]; if a.path!=b.path || a.size!=b.size || a.hash!=b.hash { fail(t,label,"source",i,loc); same=false; break } }
    testing.expectf(t,!actual.syntax_pending && !actual.cancelled,"%s: catalog incomplete",label,loc=loc)
    return same
}

cache_test_write :: proc(t:^testing.T,root,name,text:string) {
    path:=e.join_path(root,name); _=os.make_directory_all(e.join_path(root,"lib"))
    testing.expect(t,os.write_entire_file(path,transmute([]u8)text)==nil,path)
}

@test
parallel_content_scan_detects_edits_and_inventory_changes :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"content-scan")
    for i in 0..<64 {
        cache_test_write(t,root,fmt.aprintf("file%d.odin",i),fmt.aprintf("package demo\nvalue%d :: 1\n",i))
    }
    config:=e.Config{}; config.exclusions.tests=true
    catalog:=e.build_catalog(root,&config)
    testing.expect_value(t,len(catalog.sources),64)
    cache_test_write(t,root,"ignored.odin","#+test\npackage demo\n")
    testing.expect_value(t,e.count_changed_sources(root,&config,catalog.sources[:],verify_content=true),0)
    for i in ([]int{0,31,63}) {
        name:=fmt.aprintf("file%d.odin",i); path:=e.join_path(root,name)
        info,err:=os.stat(path,context.temp_allocator)
        testing.expect(t,err==nil)
        cache_test_write(t,root,name,fmt.aprintf("package demo\nvalue%d :: 2\n",i))
        testing.expect(t,os.chtimes(path,info.access_time,info.modification_time)==nil)
    }
    testing.expect_value(t,e.count_changed_sources(root,&config,catalog.sources[:],verify_content=true),3)
    testing.expect(t,os.rename(e.join_path(root,"file9.odin"),e.join_path(root,"renamed.odin"))==nil)
    testing.expect(t,os.remove(e.join_path(root,"file17.odin"))==nil)
    cache_test_write(t,root,"added.odin","package demo\nadded :: 1\n")
    testing.expect_value(t,e.count_changed_sources(root,&config,catalog.sources[:],verify_content=true),7)
}

@test
catalog_discovers_bundled_sdk_packages_on_request :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"bundled-sdk"); sdk:=e.join_path(root,"tools","compiler")
    cache_test_write(t,root,"app.odin","package app\nimport dep \"tools/compiler/core/dep\"\n")
    cache_test_write(t,e.join_path(sdk,"base","runtime"),"core.odin","package runtime\n")
    cache_test_write(t,e.join_path(sdk,"core","dep"),"dep.odin","package dep\n")
    cache_test_write(t,e.join_path(sdk,"examples"),"example.odin","package example\n")
    vendor:=e.join_path(root,"tools","ordinary_vendor")
    cache_test_write(t,vendor,"odin.exe","")
    cache_test_write(t,e.join_path(vendor,"src"),"vendor.odin","package vendor\n")
    config:=e.Config{}
    cache:=e.index_cache_path(root)
    broad:=e.build_catalog(root,&config,cache_path=cache)
    testing.expect_value(t,broad.file_count,5)
    cache_test_write(t,sdk,"odin","")
    catalog:=e.build_catalog(root,&config,cache_path=cache)
    testing.expect_value(t,catalog.file_count,3)
    testing.expect_value(t,e.count_changed_sources(root,&config,catalog.sources[:]),0)
    for source in catalog.sources {
        testing.expect(t,strings.has_suffix(source.path,"app.odin") || strings.has_suffix(source.path,"dep.odin") || strings.has_suffix(source.path,"vendor.odin"))
    }
    append(&config.library_roots,sdk)
    expanded:=e.build_catalog(root,&config)
    testing.expect_value(t,expanded.file_count,5)
    direct:=e.build_catalog(sdk,&e.Config{})
    testing.expect_value(t,direct.file_count,3)
}
// Build with the cache and compare with an uncached build of the same tree.
expect_cached_matches_fresh :: proc(t:^testing.T,root,cache:string,label:string,loc:=#caller_location) -> bool {
    config:=e.Config{}
    cached:=e.build_catalog(root,&config,nil,cache); fresh:=e.build_catalog(root,&config)
    return expect_same_catalog(t,&cached,&fresh,label,loc)
}
relation_unresolved :: proc(c:^e.Catalog,from_key,to_key:string,kind:e.Relation_Kind) -> (unresolved,found:bool) {
    for rel in c.relations { if rel.from_key==from_key && rel.to_key==to_key && rel.kind==kind { return rel.unresolved,true } }; return
}

@test
index_cache_follows_edits_additions_deletions_and_dependent_files :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    base:=test_root(t,"index-cache"); root:=e.join_path(base,"source"); cache:=e.index_cache_path(e.join_path(base,"workspace"))
    // app/main.odin never changes; its references depend on what lib declares.
    _=os.make_directory_all(e.join_path(root,"app"))
    cache_test_write(t,root,"app/main.odin",`package app
import "../lib"
Alias :: lib.Shape
main :: proc() { lib.helper(); lib.later(); x:Alias; _=x; local() }
local :: proc() { lib.helper() }
`)
    cache_test_write(t,root,"lib/lib.odin","package lib\nShape :: struct { x: int }\nhelper :: proc() {}\n")
    cache_test_write(t,root,"lib/other.odin","package lib\nunused :: proc() {}\n")
    if !expect_cached_matches_fresh(t,root,cache,"first build") { return }
    testing.expect(t,os.exists(cache),"cache written")
    app,lib:=e.canonical_path(e.join_path(root,"app")),e.canonical_path(e.join_path(root,"lib"))
    config:=e.Config{}

    // Unchanged tree: every file is reused and the cache is not rewritten.
    before,_:=os.stat(cache,context.allocator)
    reused:=e.build_catalog(root,&config,nil,cache)
    after,_:=os.stat(cache,context.allocator)
    testing.expect(t,before.modification_time==after.modification_time,"unchanged tree does not rewrite the cache")
    fresh:=e.build_catalog(root,&config)
    if !expect_same_catalog(t,&reused,&fresh,"unchanged tree") { return }

    // Same timestamp and length, different source. Refresh must use the hash.
    other_path:=e.join_path(root,"lib","other.odin")
    stat,_:=os.stat(other_path,context.allocator)
    cache_test_write(t,root,"lib/other.odin","package lib\nrename :: proc() {}\n")
    testing.expect(t,os.chtimes(other_path,stat.access_time,stat.modification_time)==nil)
    if !expect_cached_matches_fresh(t,root,cache,"same-size edit with restored timestamp") { return }
    // Read-only inspection may rebuild a changed file, but leaves the snapshot alone.
    before_bytes,_:=os.read_entire_file(cache,context.allocator)
    cache_test_write(t,root,"lib/other.odin","package lib\nunused :: proc() {}\n")
    inspected:e.Catalog
    e.build_catalog_into(&inspected,root,&config,nil,cache,nil,inspect_only=true)
    testing.expect(t,e.catalog_entry(&inspected,e.cat(lib,"::unused"))!=nil)
    after_bytes,_:=os.read_entire_file(cache,context.allocator)
    testing.expect(t,string(before_bytes)==string(after_bytes))

    // A dependency gains the declaration main calls; main itself is unchanged.
    unresolved,found:=relation_unresolved(&reused,e.cat(app,"::main"),e.cat(lib,"::later"),.Call)
    testing.expect(t,found && unresolved,"later starts unresolved")
    cache_test_write(t,root,"lib/other.odin","package lib\nunused :: proc() {}\nlater :: proc() {}\n")
    if !expect_cached_matches_fresh(t,root,cache,"declaration added elsewhere") { return }
    updated:=e.build_catalog(root,&config,nil,cache)
    unresolved,found=relation_unresolved(&updated,e.cat(app,"::main"),e.cat(lib,"::later"),.Call)
    testing.expect(t,found && !unresolved,"unchanged caller now resolves the new declaration")

    // A duplicate declaration makes the reference ambiguous.
    cache_test_write(t,root,"lib/dup.odin","package lib\nhelper :: proc() {}\n")
    if !expect_cached_matches_fresh(t,root,cache,"duplicate declaration") { return }
    // Removing the file restores it.
    testing.expect(t,os.remove(e.join_path(root,"lib/dup.odin"))==nil)
    if !expect_cached_matches_fresh(t,root,cache,"file deleted") { return }

    // The alias target changes kind, so Alias changes kind and main's use of it changes.
    cache_test_write(t,root,"lib/lib.odin","package lib\nShape :: proc() {}\nhelper :: proc() {}\n")
    if !expect_cached_matches_fresh(t,root,cache,"alias target kind changed") { return }
    cache_test_write(t,root,"lib/lib.odin","package lib\nShape :: struct { x: int }\nhelper :: proc() {}\n")
    if !expect_cached_matches_fresh(t,root,cache,"alias target restored") { return }

    // The file itself changes, including a syntax error and its recovery.
    cache_test_write(t,root,"app/main.odin","package app\nimport \"../lib\"\nmain :: proc() { lib.helper( }\n")
    if !expect_cached_matches_fresh(t,root,cache,"syntax error") { return }
    cache_test_write(t,root,"app/main.odin","package app\nimport \"../lib\"\nmain :: proc() { lib.helper() }\nadded :: proc() -> int { return 1 }\n")
    if !expect_cached_matches_fresh(t,root,cache,"edited file") { return }

    // A new package directory turns a previously unresolved import into a resolved one.
    cache_test_write(t,root,"app/extra.odin","package app\nimport \"../later_pkg\"\nuse :: proc() { later_pkg.value() }\n")
    if !expect_cached_matches_fresh(t,root,cache,"import of a missing package") { return }
    _=os.make_directory_all(e.join_path(root,"later_pkg"))
    cache_test_write(t,root,"later_pkg/value.odin","package later_pkg\nvalue :: proc() {}\n")
    if !expect_cached_matches_fresh(t,root,cache,"imported package created") { return }

    // A damaged cache is ignored and replaced.
    testing.expect(t,os.write_entire_file(cache,transmute([]u8)string("ODVIDX01 damaged"))==nil)
    if !expect_cached_matches_fresh(t,root,cache,"damaged cache") { return }
    data,_:=os.read_entire_file(cache,context.allocator)
    testing.expect(t,len(data)>100,"damaged cache replaced")
    truncated:=data[:len(data)/2]
    testing.expect(t,os.write_entire_file(cache,truncated)==nil)
    if !expect_cached_matches_fresh(t,root,cache,"truncated cache") { return }

    // Different indexing inputs never reuse records.
    other:=e.Config{target="linux_amd64"}
    with_cache:=e.build_catalog(root,&other,nil,cache); without:=e.build_catalog(root,&other)
    expect_same_catalog(t,&with_cache,&without,"different target")
}

@test
index_job_publishes_cached_catalog_before_syntax :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    base:=test_root(t,"index-cache-job"); root:=e.join_path(base,"source"); cache:=e.index_cache_path(e.join_path(base,"workspace"))
    _=os.make_directory_all(e.join_path(root,"app"))
    for i in 0..<12 { cache_test_write(t,root,fmt.aprintf("app/file_%02d.odin",i),fmt.aprintf("package app\nf_%02d :: proc() -> int {{ return %d }}\nT_%02d :: struct {{ v: int }}\n",i,i,i)) }
    config:=e.Config{}
    first:=e.start_job(.Index,root,config,cache_path=cache); wait_job(t,first)
    testing.expect(t,!first.catalog.syntax_pending && len(first.syntax.files)==0,"an uncached index finishes complete")
    testing.expect_value(t,e.job_index_progress(first).stage,e.Index_Stage.Ready)
    e.destroy_job(first)
    job:=e.start_job(.Index,root,config,cache_path=cache); defer e.destroy_job(job)
    for _ in 0..<1000 { if e.job_preview_ready(job) { break }; time.sleep(time.Millisecond) }
    testing.expect(t,e.job_preview_ready(job))
    wait_job(t,job)
    c:=&job.catalog
    p:=e.job_index_progress(job)
    testing.expect(t,p.stage==.Ready && p.completed==12 && p.total==12,"every cached file completed the deferred syntax stage")
    testing.expect(t,c.syntax_pending && !job.syntax.stale && len(job.syntax.files)==12,"cached files wait for syntax")
    for entry in c.entries { if entry.kind==.Procedure { testing.expect(t,entry.body==nil && entry.file!=nil && len(entry.file.src)>0,"declarations and source are available first"); break } }
    e.apply_catalog_syntax(c,&job.syntax)
    fresh:=e.build_catalog(root,&config)
    expect_same_catalog(t,c,&fresh,"job after syntax")
}


@test
index_cache_recovers_one_damaged_block_and_reports_save_failures :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    base:=test_root(t,"index-cache-block"); root:=e.join_path(base,"src")
    cache:=e.index_cache_path(base); config:=e.Config{}
    cache_test_write(t,root,"a.odin","package fixture\na :: proc() {}\n")
    cache_test_write(t,root,"b.odin","package fixture\nb :: proc() { a() }\n")
    first:=e.start_job(.Index,root,config,cache_path=cache)
    for !e.job_preview_ready(first) { time.sleep(time.Millisecond) }
    // Closing as soon as the catalog becomes available still commits the snapshot.
    e.destroy_job(first)
    data,err:=os.read_entire_file(cache,context.allocator)
    if !testing.expect(t,err==nil && len(data)>0) { return }
    data[len(data)-1]~=1
    testing.expect(t,os.write_entire_file(cache,data)==nil)
    job:=e.start_job(.Index,root,config,cache_path=cache); defer e.destroy_job(job); wait_job(t,job)
    testing.expect_value(t,len(job.syntax.files),1)
    e.apply_catalog_syntax(&job.catalog,&job.syntax)
    fresh:=e.build_catalog(root,&config)
    expect_same_catalog(t,&job.catalog,&fresh,"one damaged record")
    bad:=e.start_job(.Index,root,config,cache_path=e.join_path(root,"a.odin","index.bin")); defer e.destroy_job(bad)
    wait_job(t,bad)
    testing.expect(t,bad.cache_error!="" && bad.exit_code==0 && len(bad.catalog.entries)==len(fresh.entries))
}


@test
focus_scan_counts_sources_once_across_overlapping_roots_and_imports :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    base:=test_root(t,"index-source-scan"); root:=e.join_path(base,"src"); dep:=e.join_path(base,"dep")
    cache_test_write(t,root,"main.odin","package fixture\nimport \"../dep\"\n")
    cache_test_write(t,root,"lib/extra.odin","package extra\n")
    cache_test_write(t,dep,"dep.odin","package dep\n")
    config:=e.Config{}; append(&config.library_roots,e.join_path(root,"lib"))
    catalog:=e.build_catalog(root,&config)
    testing.expect_value(t,catalog.file_count,3)
    _=os.make_directory_all(e.join_path(root,"build"))
    cache_test_write(t,root,"build/ignored.odin","package ignored\n")
    testing.expect_value(t,e.count_changed_sources(root,&config,catalog.sources[:]),0)
    cache_test_write(t,dep,"added.odin","package dep\n")
    cache_test_write(t,root,"main.odin","package fixture\n")
    testing.expect(t,os.remove(e.join_path(root,"lib","extra.odin"))==nil)
    testing.expect_value(t,e.count_changed_sources(root,&config,catalog.sources[:]),3)
}

@test
small_saves_preserve_base_and_unaffected_records :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    base:=test_root(t,"incremental-index"); root:=e.join_path(base,"src"); cache:=e.index_cache_path(base)
    cfg:=e.Config{}
    cache_test_write(t,root,"a.odin","package fixture\nfirst :: proc() { later() }\n")
    cache_test_write(t,root,"b.odin","package fixture\nsecond :: proc() {}\n")
    cache_test_write(t,root,"c.odin","package fixture\nthird :: proc() {}\n")
    _=e.build_catalog(root,&cfg,cache_path=cache)
    initial,_:=os.read_entire_file(cache,context.allocator); stat,_:=os.stat(cache,context.allocator)
    delta:=e.cat(cache,".changes"); records:=e.cat(cache,".records")
    // Both the edited declaration and its otherwise unchanged caller must be committed.
    cache_test_write(t,root,"b.odin","package fixture\nlater :: proc() {}\n")
    if !expect_cached_matches_fresh(t,root,cache,"changed resolution") { return }
    files,err:=os.read_all_directory_by_path(records,context.allocator)
    if !testing.expect(t,err==nil && len(files)==2 && os.exists(delta)) { return }
    cache_test_write(t,root,"c.odin","package fixture\nrenamed :: proc() {}\n")
    if !expect_cached_matches_fresh(t,root,cache,"second edit") { return }
    for record in files {
        after,read_error:=os.stat(record.fullpath,context.allocator)
        testing.expect(t,read_error==nil && record.modification_time==after.modification_time,"previously saved record was rewritten")
    }
    saved,_:=os.stat(delta,context.allocator)
    job:=e.start_job(.Index,root,cfg,cache_path=cache); wait_job(t,job)
    testing.expect(t,len(job.syntax.files)==3 && job.cache_error=="","all edited, dependent and cached files reopened")
    e.destroy_job(job)
    unchanged,_:=os.stat(delta,context.allocator)
    testing.expect(t,saved.modification_time==unchanged.modification_time)
    // A lost record and a torn manifest independently fall back to source.
    testing.expect(t,os.remove(files[0].fullpath)==nil)
    if !expect_cached_matches_fresh(t,root,cache,"lost record") { return }
    testing.expect(t,os.write_entire_file(delta,"truncated")==nil)
    if !expect_cached_matches_fresh(t,root,cache,"lost manifest") { return }
    cache_test_write(t,root,"b.odin","package fixture\nsecond :: proc() {}\n")
    cache_test_write(t,root,"c.odin","package fixture\nthird :: proc() {}\n")
    if !expect_cached_matches_fresh(t,root,cache,"reverted to original sources") { return }
    remaining,_:=os.read_all_directory_by_path(records,context.allocator)
    testing.expect(t,len(remaining)==0 && !os.exists(delta),"obsolete record files were reclaimed")
    // Inserting a file first shifts every position but only adds one manifest entry.
    cache_test_write(t,root,"00.odin","package fixture\nadded :: proc() {}\n")
    if !expect_cached_matches_fresh(t,root,cache,"insert before existing files") { return }
    added:=e.join_path(root,"00.odin")
    manifest,_:=os.read_entire_file(delta,context.allocator)
    testing.expect(t,len(manifest)>0 && len(manifest)<len(added)+80,"shifted files should take no space in the manifest")
    job=e.start_job(.Index,root,cfg,cache_path=cache); wait_job(t,job)
    testing.expect(t,len(job.syntax.files)==4 && job.cache_error=="")
    e.destroy_job(job)
    testing.expect(t,os.remove(added)==nil)
    if !expect_cached_matches_fresh(t,root,cache,"removed inserted file") { return }
    testing.expect(t,!os.exists(delta))
    final,_:=os.read_entire_file(cache,context.allocator); final_stat,_:=os.stat(cache,context.allocator)
    testing.expect(t,string(final)==string(initial) && final_stat.modification_time==stat.modification_time,"incremental saves must leave the base untouched")
}

@test
failed_incremental_save_can_retry_without_replacing_base :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    fixture:=test_root(t,"incremental-save-retry"); root:=e.join_path(fixture,"src"); cache:=e.index_cache_path(fixture)
    config:=e.Config{}
    cache_test_write(t,root,"a.odin","package fixture\na :: 1\n")
    _=e.build_catalog(root,&config,cache_path=cache)
    base,_:=os.stat(cache,context.allocator)
    // Obstruct the manifest rename after the new record has been staged.
    manifest:=e.cat(cache,".changes")
    if !testing.expect(t,os.make_directory(manifest)==nil) { return }
    cache_test_write(t,root,"a.odin","package fixture\nb :: 2\n")
    job:=e.start_job(.Index,root,config,cache_path=cache); wait_job(t,job)
    testing.expect(t,job.cache_error!="" && job.exit_code==0)
    e.destroy_job(job)
    staged,err:=os.read_all_directory_by_path(e.cat(cache,".records"),context.allocator)
    testing.expect(t,err==nil && len(staged)==1)
    if !testing.expect(t,os.remove(manifest)==nil) { return }
    if !expect_cached_matches_fresh(t,root,cache,"retry interrupted save") { return }
    job=e.start_job(.Index,root,config,cache_path=cache); wait_job(t,job)
    testing.expect(t,job.cache_error=="" && len(job.syntax.files)==1 && os.exists(manifest))
    e.destroy_job(job)
    after,_:=os.stat(cache,context.allocator)
    testing.expect(t,after.modification_time==base.modification_time)
}
