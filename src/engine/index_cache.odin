package engine

import "base:runtime"
import "core:os"
import "core:fmt"
import "core:strings"
import "core:hash"
import "core:hash/xxhash"
import "core:mem"
import "core:sync"
import "core:path/filepath"
import "core:encoding/endian"
import ast "core:odin/ast"

// Persistent index cache.
//
// The cache lets reopening a project skip parsing and indexing files whose
// content has not changed. The workspace's .odviser/cache directory contains a
// base snapshot (index.bin), plus a manifest and per-file records after edits.
// It is written only where the editor may save metadata and has its own .gitignore.
//
// Change handling:
// - Every file is read and hashed on every index. A cached record is reused only
//   when the file's path, size, and FNV-1a content hash all match. Edited, added,
//   and removed files are therefore always re-indexed, regardless of timestamps.
// - A record also stores the catalog keys its references looked up, with what each
//   key resolved to (exists, kind, active, conditional, unique). If any of those
//   answers differ in the new symbol table, because another file added, removed,
//   or changed a declaration, the file is parsed again and its references re-walked.
// - The header carries a signature of everything else indexing depends on: the
//   cache format version, the Odin parser build, the target platform, the project
//   root, and the indexing configuration. Any difference discards the whole cache.
// - Import relations, diagnostics, package entries, and source classification are
//   always recomputed from the records, so a newly created dependency folder or a
//   moved project root is never served stale.
//
// Bump INDEX_CACHE_VERSION whenever catalog.odin changes what it records for a
// file, or how relations are derived from the symbol table.
INDEX_CACHE_VERSION :: 10
index_writer_mutex:sync.Mutex
INDEX_CACHE_MAGIC :: u64(0x31305844_4956444f) // "ODVIDX01"

index_cache_path :: proc(root:string) -> string { return join_path(project_cache_dir(root),"index.bin") }

// What one catalog key resolved to when a file's references were walked.
Index_Key_Signature :: struct { exists,active,conditional,unique:bool, kind:Catalog_Kind }
Index_Query :: struct { key:string, signature:Index_Key_Signature }
Index_Import :: struct { name,path:string, source:Source_Location }
// Indexing facts for a declaration entry that are not stored on Catalog_Entry.
Index_Entry_Info :: struct {
    // Kind and members before the type-alias pass, used when the symbol table changes.
    base_kind:Catalog_Kind, base_members:string,
    alias_candidate,alias_indirect,resolved_alias:bool,
    alias_key,alias_name,alias_members:string,
    // Reference relations produced by this entry, in catalog order.
    relation_count:int,
}
// Everything one file contributed to the catalog before cross-file resolution.
// Entries keep their kind and members from before the type-alias pass.
Index_File_Record :: struct {
    encoded:[]u8,
    parsed_ok,active,private,has_package_decl:bool,
    package_name,package_documentation:string, package_source:Source_Location,
    entries:[]Catalog_Entry, infos:[]Index_Entry_Info,
    imports:[]Index_Import,
    relations:[]Relation,
    queries:[]Index_Query,
}
Index_Cache_Block :: struct {
    size:i64, hash:u64, data:[]u8,
    external:bool, record_id:u64,
}
Index_Cache :: struct {
    base,files:map[string]Index_Cache_Block,
    base_id,base_order,file_order:u64, base_stat:os.File_Info, records_dir:string,
}
// One file of a catalog build.
Index_File_Build :: struct {
    file:^ast.File, source:Catalog_Source, parsed_ok:bool,
    // The reused cache record; nil when the file was parsed and indexed now.
    record:^Index_File_Record,
    // syntax: the file's ast.File and entry syntax are attached.
    // walk: its references were walked in this build rather than reused.
    syntax,walk:bool,
    // Declaration entries are [first_entry,decl_end); the file's import entries follow.
    first_entry,decl_end:int,
    first_chunk,chunk_end:int,
    imports:[dynamic]Index_Import,
    has_package_decl:bool, package_source:Source_Location, package_documentation:string,
}

index_key_signature :: proc(s:^Index_State,key:string) -> Index_Key_Signature {
    target:=indexed_entry(s,key); if target==nil { return {} }
    return {exists=true,active=target.active,conditional=target.conditional,unique=s.symbol_counts[key]==1,kind=target.kind}
}

analysis_signature :: proc(index_signature:u64,config:^Config) -> u64 {
    result:=index_signature
    for setting in ([3]string{config.compiler,config.entry_package,config.working_directory}) {
        result=index_order_append(result,setting)
    }
    return result
}

index_cache_signature :: proc(root:string,config:^Config) -> u64 {
    b:strings.Builder; strings.builder_init(&b,context.temp_allocator)
    fmt.sbprintf(&b,"%d\x00%s\x00%s\x00%v\x00%v\x00%s\x00%s\x00%s\x00",
        INDEX_CACHE_VERSION,ODIN_VERSION,ODIN_VERSION_HASH,ODIN_OS,ODIN_ARCH,root,config.target,config.odin_root)
    for path in config.library_roots { fmt.sbprintf(&b,"L%s\x00",path) }
    for path in config.loaded_packages { fmt.sbprintf(&b,"P%s\x00",path) }
    for collection in config.collections { fmt.sbprintf(&b,"C%s=%s\x00",collection.name,collection.path) }
    for define in config.defines { fmt.sbprintf(&b,"D%s\x00",define) }
    if config.exclusions.include_git_ignored { strings.write_string(&b,"include-git-ignored\x00") }
    if config.exclusions.tests { strings.write_string(&b,"exclude-tests\x00") }
    for path in config.exclusions.paths { fmt.sbprintf(&b,"X%s\x00",path) }
    return hash.fnv64a(transmute([]u8)strings.to_string(b))
}

// Binary encoding: little-endian integers; strings are indices into a table that
// precedes each file record. IDs and locations use variable-length integers.
// A trailing checksum covers each record. Decoded strings point into the loaded data,
// which is allocated with the catalog's allocator.
Cache_Writer :: struct { body:[dynamic]u8, ids:map[string]u32, table:[dynamic]string }
cw_bytes :: proc(w:^Cache_Writer,value:$T) { value:=value; append(&w.body,..mem.ptr_to_bytes(&value)) }
cw_u8 :: proc(w:^Cache_Writer,value:u8) { append(&w.body,value) }
cw_u32 :: proc(w:^Cache_Writer,value:int) { cw_bytes(w,u32le(value)) }
cw_i64 :: proc(w:^Cache_Writer,value:i64) { cw_bytes(w,i64le(value)) }
cw_u64 :: proc(w:^Cache_Writer,value:u64) { cw_bytes(w,u64le(value)) }
// File-local string IDs and source coordinates are usually small.
cw_varuint :: proc(w:^Cache_Writer,n:int) {
    value:=u32(n)
    for value>=128 { cw_u8(w,u8(value)|0x80); value>>=7 }
    cw_u8(w,u8(value))
}
cw_str :: proc(w:^Cache_Writer,value:string) {
    id,known:=w.ids[value]
    if !known { id=u32(len(w.table)); w.ids[value]=id; append(&w.table,value) }
    cw_varuint(w,int(id))
}
cw_location :: proc(w:^Cache_Writer,l:Source_Location) { cw_str(w,l.file); cw_varuint(w,l.line); cw_varuint(w,l.column); cw_varuint(w,l.offset); cw_varuint(w,l.end_offset) }
cw_flags :: proc(w:^Cache_Writer,values:..bool) { flags:u8; for value,i in values { if value { flags|=1<<u8(i) } }; cw_u8(w,flags) }
cw_parameters :: proc(w:^Cache_Writer,params:[]Parameter) { cw_u32(w,len(params)); for param in params { cw_str(w,param.name); cw_str(w,param.type_name) } }

Cache_Reader :: struct { data:[]u8, at:int, ok:bool, table:[]string }
cr_take :: proc(r:^Cache_Reader,size:int) -> []u8 {
    if !r.ok || size<0 || r.at+size>len(r.data) { r.ok=false; return nil }
    bytes:=r.data[r.at:r.at+size]; r.at+=size; return bytes
}
cr_u8 :: proc(r:^Cache_Reader) -> u8 { bytes:=cr_take(r,1); if bytes==nil { return 0 }; return bytes[0] }
cr_u32 :: proc(r:^Cache_Reader) -> int { value,_:=endian.get_u32(cr_take(r,4),.Little); return int(value) }
cr_i64 :: proc(r:^Cache_Reader) -> i64 { value,_:=endian.get_i64(cr_take(r,8),.Little); return value }
cr_u64 :: proc(r:^Cache_Reader) -> u64 { value,_:=endian.get_u64(cr_take(r,8),.Little); return value }
cr_varuint :: proc(r:^Cache_Reader) -> int {
    result:u32
    for shift:u32=0; shift<=28; shift+=7 {
        b:=cr_u8(r)
        if shift==28 && b>15 { break }
        result|=u32(b & 0x7f)<<shift
        if b<128 { return int(result) }
    }
    r.ok=false; return 0
}
cr_str :: proc(r:^Cache_Reader) -> string { id:=cr_varuint(r); if id>=len(r.table) { r.ok=false; return "" }; return r.table[id] }
cr_count :: proc(r:^Cache_Reader,min_bytes:=1) -> int {
    // Bound allocations by the smallest possible encoded item in this section.
    count:=cr_u32(r); if !r.ok || count>(len(r.data)-r.at)/min_bytes { r.ok=false; return 0 }; return count
}
cr_location :: proc(r:^Cache_Reader) -> Source_Location { return {file=cr_str(r),line=cr_varuint(r),column=cr_varuint(r),offset=cr_varuint(r),end_offset=cr_varuint(r)} }
cr_flag :: proc(flags:u8,index:u8) -> bool { return flags&(1<<index)!=0 }
cr_parameters :: proc(r:^Cache_Reader) -> [dynamic]Parameter {
    count:=cr_count(r,2); if count==0 { return nil }
    result:=make([dynamic]Parameter,count)
    for &param in result { param.name=cr_str(r); param.type_name=cr_str(r) }
    return result
}

// The optional previous base can be reused under the writer lock. fstat on the
// opened file supplies an identity on Windows as well as POSIX.
load_index_cache :: proc(path:string,signature:u64,previous:^Index_Cache=nil) -> ^Index_Cache {
    file,err:=os.open(path); if err!=nil { return nil }; defer os.close(file)
    stat,stat_err:=os.fstat(file,context.allocator); if stat_err!=nil { return nil }
    if previous!=nil {
        old:=previous.base_stat
        if old.inode!=0 && stat.inode==old.inode && stat.device==old.device &&
           stat.size==old.size && stat.modification_time==old.modification_time { return previous }
    }
    data,read_err:=os.read_entire_file(file,context.allocator); if read_err!=nil { return nil }
    r:=Cache_Reader{data=data,ok=true}
    if cr_u64(&r)!=INDEX_CACHE_MAGIC || cr_u32(&r)!=INDEX_CACHE_VERSION || cr_u64(&r)!=signature || !r.ok { return nil }
    file_count:=cr_count(&r,24)
    cache:=new(Index_Cache); cache.files=make(map[string]Index_Cache_Block,file_count)
    for _ in 0..<file_count {
        name:=string(cr_take(&r,cr_u32(&r)))
        size:=cr_i64(&r); content_hash:=cr_u64(&r)
        block:=cr_take(&r,cr_u32(&r))
        if !r.ok || name=="" || name in cache.files { return nil }
        cache.files[name]={size=size,hash=content_hash,data=block}
        cache.base_order=index_order_append(cache.base_order,name)
    }
    if !r.ok || r.at!=len(r.data) { return nil }
    cache.base=cache.files; cache.base_stat=stat; cache.base_id=xxhash.XXH64(data); cache.file_order=cache.base_order
    cache.records_dir=cat(path,".records")
    changes,changes_err:=os.read_entire_file(cat(path,".changes"),context.allocator)
    if changes_err==nil { apply_index_changes(cache,changes) }
    return cache
}

// Decode on the file's read worker, only after verifying the source hash.
// Each block owns its string table, so unchanged blocks can be copied verbatim.
decode_index_record :: proc(data:[]u8) -> ^Index_File_Record {
    if len(data)<8 { return nil }
    content:=data[:len(data)-8]
    checksum,_:=endian.get_u64(data[len(content):],.Little)
    if xxhash.XXH64(content)!=checksum { return nil }
    r:=Cache_Reader{data=content,ok=true}
    r.table=make([]string,cr_count(&r,4))
    for &value in r.table { value=string(cr_take(&r,cr_u32(&r))) }
    record:=new(Index_File_Record); record.encoded=data
    flags:=cr_u8(&r)
    record.parsed_ok,record.active,record.private,record.has_package_decl=cr_flag(flags,0),cr_flag(flags,1),cr_flag(flags,2),cr_flag(flags,3)
    record.package_name=cr_str(&r); record.package_documentation=cr_str(&r); record.package_source=cr_location(&r)
    entry_count:=cr_count(&r,30)
    record.entries=make([]Catalog_Entry,entry_count); record.infos=make([]Index_Entry_Info,entry_count)
    for &entry,i in record.entries {
        entry.key=cr_str(&r); entry.name=cr_str(&r); entry.package_name=cr_str(&r); entry.package_path=cr_str(&r)
        entry.signature=cr_str(&r); entry.documentation=cr_str(&r); entry.members=cr_str(&r); entry.restrictions=cr_str(&r); entry.foreign_link_name=cr_str(&r)
        role:=cr_u8(&r); if role>u8(max(Foreign_Role)) { return nil }
        entry.foreign_role=Foreign_Role(role)
        if entry.foreign_role!=.None {
            entry.foreign_library=cr_str(&r)
            entry.foreign_paths=make([]string,cr_count(&r))
            for &path in entry.foreign_paths { path=cr_str(&r) }
        }
        kind:=cr_u8(&r); if kind>u8(max(Catalog_Kind)) { return nil }; entry.kind=Catalog_Kind(kind)
        entry.source=cr_location(&r)
        entry.params=cr_parameters(&r); entry.results=cr_parameters(&r)
        entry_flags:=cr_u8(&r); entry.callable,entry.active,entry.conditional=cr_flag(entry_flags,0),cr_flag(entry_flags,1),cr_flag(entry_flags,2)
        info:=&record.infos[i]
        info.alias_candidate,info.alias_indirect=cr_flag(entry_flags,3),cr_flag(entry_flags,4)
        info.resolved_alias=cr_flag(entry_flags,5); entry.nested_literal=cr_flag(entry_flags,6)
        entry.foreign_c_abi=cr_flag(entry_flags,7)
        info.base_kind=entry.kind; info.base_members=entry.members
        info.alias_key=cr_str(&r); info.alias_name=cr_str(&r); info.alias_members=cr_str(&r); info.relation_count=cr_u32(&r)
    }
    record.imports=make([]Index_Import,cr_count(&r,7))
    for &item in record.imports { item.name=cr_str(&r); item.path=cr_str(&r); item.source=cr_location(&r) }
    record.relations=make([]Relation,cr_count(&r,10))
    for &rel in record.relations {
        rel.from_key=cr_str(&r); rel.to_key=cr_str(&r); rel.label=cr_str(&r)
        kind:=cr_u8(&r); if kind>u8(max(Relation_Kind)) { return nil }; rel.kind=Relation_Kind(kind)
        rel_flags:=cr_u8(&r); rel.unresolved,rel.conditional,rel.nested_procedure=cr_flag(rel_flags,0),cr_flag(rel_flags,1),cr_flag(rel_flags,2)
        rel.source=cr_location(&r)
    }
    record.queries=make([]Index_Query,cr_count(&r,3))
    for &query in record.queries {
        query.key=cr_str(&r)
        kind:=cr_u8(&r); if kind>u8(max(Catalog_Kind)) { return nil }
        query_flags:=cr_u8(&r)
        query.signature={exists=cr_flag(query_flags,0),active=cr_flag(query_flags,1),conditional=cr_flag(query_flags,2),unique=cr_flag(query_flags,3),kind=Catalog_Kind(kind)}
    }
    total:=0; for info in record.infos { total+=info.relation_count }
    if total!=len(record.relations) { return nil }
    if !r.ok || r.at!=len(r.data) { return nil }
    return record
}

// Encode a changed record using short-lived scratch. Only the resulting bytes
// survive until the cache save is published.
encode_index_record :: proc(s:^Index_State,build:^Index_File_Build,relations:[]Relation,output:mem.Allocator) -> []u8 {
    heap:=runtime.default_context().allocator
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena,heap,heap); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    c:=s.catalog; record:=build.record
    w:Cache_Writer
    facts:=s.file_facts[build.file]
    has_decl,package_source,documentation:=build.has_package_decl,build.package_source,build.package_documentation
    if record!=nil { has_decl,package_source,documentation=record.has_package_decl,record.package_source,record.package_documentation }
    cw_flags(&w,build.parsed_ok,facts.active,facts.private,has_decl)
    // A lazy file may be attached by the editor while saving its cached record.
    package_name:=record.package_name if record!=nil else build.file.pkg_name
    cw_str(&w,package_name); cw_str(&w,documentation); cw_location(&w,package_source)
    cw_u32(&w,build.decl_end-build.first_entry)
    for i in build.first_entry..<build.decl_end {
        entry:=&c.entries[i]; info:=&s.infos[i]
        // Store the kind before the type-alias pass; the next build repeats that pass.
        kind,members:=info.base_kind,info.base_members
        cw_str(&w,entry.key); cw_str(&w,entry.name); cw_str(&w,entry.package_name); cw_str(&w,entry.package_path)
        cw_str(&w,entry.signature); cw_str(&w,entry.documentation); cw_str(&w,members); cw_str(&w,entry.restrictions); cw_str(&w,entry.foreign_link_name)
        cw_u8(&w,u8(entry.foreign_role))
        if entry.foreign_role!=.None {
            cw_str(&w,entry.foreign_library); cw_u32(&w,len(entry.foreign_paths))
            for path in entry.foreign_paths { cw_str(&w,path) }
        }
        cw_u8(&w,u8(kind)); cw_location(&w,entry.source)
        cw_parameters(&w,entry.params[:]); cw_parameters(&w,entry.results[:])
        cw_flags(&w,entry.callable,entry.active,entry.conditional,info.alias_candidate,info.alias_indirect,kind==.Constant && entry.kind==.Type,entry.nested_literal,entry.foreign_c_abi)
        cw_str(&w,info.alias_key); cw_str(&w,info.alias_name); cw_str(&w,info.alias_members); cw_u32(&w,info.relation_count)
    }
    imports:=build.imports[:]; if record!=nil { imports=record.imports }
    cw_u32(&w,len(imports)); for item in imports { cw_str(&w,item.name); cw_str(&w,item.path); cw_location(&w,item.source) }
    cw_u32(&w,len(relations))
    for rel in relations {
        cw_str(&w,rel.from_key); cw_str(&w,rel.to_key); cw_str(&w,rel.label); cw_u8(&w,u8(rel.kind))
        cw_flags(&w,rel.unresolved,rel.conditional,rel.nested_procedure); cw_location(&w,rel.source)
    }
    queries:[dynamic]Index_Query
    if build.walk {
        seen:=make(map[string]bool)
        for i in build.first_entry..<build.decl_end { for key in index_entry_queries(s,build,i) {
            if key in seen { continue }; seen[key]=true
            append(&queries,Index_Query{key,index_key_signature(s,key)})
        } }
    } else { append(&queries,..record.queries) }
    cw_u32(&w,len(queries))
    for query in queries { q:=query.signature; cw_str(&w,query.key); cw_u8(&w,u8(q.kind)); cw_flags(&w,q.exists,q.active,q.conditional,q.unique) }
    size:=12+4*len(w.table)+len(w.body)
    for value in w.table { size+=len(value) }
    block:=Cache_Writer{body=make([dynamic]u8,0,size,output)}
    cw_u32(&block,len(w.table))
    for value in w.table { cw_u32(&block,len(value)); append(&block.body,..transmute([]u8)value) }
    append(&block.body,..w.body[:])
    cw_u64(&block,xxhash.XXH64(block.body[:]))
    return block.body[:]
}

save_index_cache :: proc(s:^Index_State,path:string,signature:u64) -> string {
    owner:=context.allocator
    arena:mem.Dynamic_Arena; heap:=runtime.default_context().allocator
    mem.dynamic_arena_init(&arena,heap,heap); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    // The editor can report this failure long after the worker returns.
    // Clone before returning, while the scratch storage is still alive.
    err:=save_index_cache_in_arena(s,path,signature)
    if err!="" { return strings.clone(err,owner) }
    return ""
}

save_index_cache_in_arena :: proc(s:^Index_State,path:string,signature:u64) -> string {
    // Imports precede the reference relations, which are in file/entry order.
    first_relation:=len(s.catalog.relations)
    for info in s.infos { first_relation-=info.relation_count }
    blocks:=make([][]u8,len(s.builds))
    changed:[dynamic]int
    ranges:=make([][2]int,len(s.builds))
    for &build,b in s.builds {
        first:=first_relation
        reuse:=build.record!=nil && !build.walk
        for i in build.first_entry..<build.decl_end {
            info:=&s.infos[i]; first_relation+=info.relation_count
            if info.resolved_alias!=(info.base_kind==.Constant && s.catalog.entries[i].kind==.Type) { reuse=false }
        }
        if reuse { blocks[b]=build.record.encoded; continue }
        ranges[b]={first,first_relation}; append(&changed,b)
    }
    Work :: struct { state:^Index_State, changed:[]int, ranges:[][2]int, blocks:[][]u8 }
    work:=Work{s,changed[:],ranges,blocks}
    // Once published, finish this atomic save even if the editor closes.
    save_workers:=Index_State{catalog=s.catalog}
    run_parallel_index(&save_workers,len(changed),&work,proc(data:rawptr,index:int) {
        w:=(^Work)(data); b:=w.changed[index]; span:=w.ranges[b]
        w.blocks[b]=encode_index_record(w.state,&w.state.builds[b],w.state.catalog.relations[span[0]:span[1]],context.allocator)
    })
    // POSIX record locks are process-scoped. Serialize jobs within this process too.
    sync.mutex_lock(&index_writer_mutex); defer sync.mutex_unlock(&index_writer_mutex)
    dir:=filepath.dir(path)
    lock_path:=cat(path,".lock")
    for output in ([]string{lock_path,path,cat(path,".changes"),cat(path,".records")}) {
        if err:=validate_plain_path(output); err!="" { return err }
    }
    owner:Project_Root
    if s.job!=nil { owner=s.job.owner }
    lock,err:=open_metadata_lock(lock_path,owner); if err!="" { return err }
    defer os.close(lock)
    if !lock_metadata_file(lock) { return "Cannot lock index cache" }
    if err:=ensure_cache_ignore(dir,owner); err!="" { return err }
    // Another writer may have created or replaced the base during this job.
    if cache:=load_index_cache(path,signature,s.cache); cache!=nil {
        return save_index_changes(s,cache,path,blocks,owner)
    }
    size:=24
    for block,b in blocks { size+=24+len(s.builds[b].source.path)+len(block) }
    snapshot:=Cache_Writer{body=make([dynamic]u8,0,size)}
    cw_u64(&snapshot,INDEX_CACHE_MAGIC); cw_u32(&snapshot,INDEX_CACHE_VERSION); cw_u64(&snapshot,signature); cw_u32(&snapshot,len(blocks))
    for block,b in blocks {
        source:=&s.builds[b].source
        cw_u32(&snapshot,len(source.path)); append(&snapshot.body,..transmute([]u8)source.path)
        cw_i64(&snapshot,source.size); cw_u64(&snapshot,source.hash)
        cw_u32(&snapshot,len(block)); append(&snapshot.body,..block)
    }
    if err:=write_metadata_file(path,snapshot.body[:],owner=owner); err!="" { return err }
    // A mismatched base digest already invalidates any old manifest. Remove the
    // obsolete sidecars only after the replacement has been published.
    changes:=cat(path,".changes")
    if !remove_metadata(changes,owner) { return "Cannot remove old index changes." }
    clean_index_records(cat(path,".records"),nil,owner)
    return ""
}

// How many files differ between disk and the sources a catalog was built from:
// added, removed, or with a different size or modification time. It lists the
// directories indexing would read, plus every directory a source came from, and
// normally reads no file contents. Before serving a persisted analysis in an
// existing session, verify content even if both size and timestamp still match.
count_changed_sources :: proc(root:string,config:^Config,sources:[]Catalog_Source,job:^Job=nil,
                             verify_content:=false,imported_directories:[]string=nil,stop:^bool=nil,guard:^Source_Guard=nil,
                             unreadable:^string=nil) -> int {
    bench_begin:=bench_now(); defer bench_end(.verification,bench_begin)
    resolved:=resolved_config(root,config^); config:=&resolved
    known:=make(map[string]Catalog_Source,len(sources))
    c:=Catalog{root=canonical_path(root)}
    c.git_ignore=load_git_ignore(c.root,config.exclusions,job,stop)
    if job!=nil && job.kind==.Scan { job.git_ignore=c.git_ignore }
    if config.exclusions.tests {
        // Revisit production packages that the last index reached inside a
        // test directory, including packages that were empty at the time.
        for path in imported_directories {
            if source_test_directory(path,c.root) { c.test_scope.production_imports[path]=true }
        }
        for source in sources {
            pkg:=canonical_path(filepath.dir(source.path))
            if source_test_directory(pkg,c.root) { c.test_scope.production_imports[pkg]=true }
        }
    }
    state:=Index_State{catalog=&c,config=config,job=job,guard=guard}
    packages:=discover_catalog_packages(&state)
    if unreadable!=nil && c.unreadable_source!="" { unreadable^=c.unreadable_source; return 0 }
    for directory in imported_directories {
        if state.seen[directory] { continue }; state.seen[directory]=true
        pkg:=analysis_catalog_directory(&state,directory,nil)
        // Optional imports may legitimately be absent. A directory that
        // exists but cannot be enumerated cannot certify a complete export.
        if unreadable!=nil && pkg.read_failed {
            if _,err:=os.stat(directory,context.temp_allocator); err!=.Not_Exist { unreadable^=directory; return 0 }
        }
        if pkg.found { append(&packages,pkg) }
    }
    for source in sources {
        known[source.path]=source
        directory:=canonical_path(filepath.dir(source.path))
        if state.seen[directory] { continue }; state.seen[directory]=true
        if pkg:=analysis_catalog_directory(&state,directory,nil); pkg.found { append(&packages,pkg) }
    }
    // Match the inventory on one thread. Independent reads can then run
    // concurrently without sharing the mutable map or an error destination.
    Check :: struct {
        path:string,
        size:i64,
        hash:u64,
        found,differs,unreadable:bool,
    }
    checks:[dynamic]Check
    if verify_content { reserve(&checks,len(sources)) }
    changed:=0
    for pkg in packages {
        if index_cancelled(&state) { return 0 }
        for file in pkg.files {
            source,found:=known[file.fullpath]
            if stop!=nil && sync.atomic_load(stop) { return 0 }
            if verify_content || !found && config.exclusions.tests {
                append(&checks,Check{path=file.fullpath,size=source.size,hash=source.hash,found=found})
            } else if !found || source.size!=file.size || source.modified!=file.modified { changed+=1 }
            if found { delete_key(&known,file.fullpath) }
        }
    }
    if len(checks)>0 {
        Work :: struct { checks:[]Check, exclude_tests:bool, stop:^bool }
        work:=Work{checks[:],config.exclusions.tests,stop}
        run_parallel_index(&state,len(checks),&work,proc(raw:rawptr,i:int) {
            w:=(^Work)(raw)
            if w.stop!=nil && sync.atomic_load(w.stop) { return }
            item:=&w.checks[i]
            heap:=runtime.heap_allocator()
            data,err:=os.read_entire_file(item.path,heap)
            defer delete(data,heap)
            if err!=nil {
                item.unreadable=err!=.Not_Exist
                item.differs=item.found
            } else if item.found {
                item.differs=item.size!=i64(len(data)) || item.hash!=hash.fnv64a(data)
            } else {
                item.differs= !w.exclude_tests || !source_has_test_tag(string(data))
            }
        },min_parallel=32)
        if index_cancelled(&state) || stop!=nil && sync.atomic_load(stop) { return 0 }
        for item in checks {
            if item.unreadable && unreadable!=nil { unreadable^=item.path; return 0 }
            if item.differs { changed+=1 }
        }
    }
    return changed+len(known)
}
