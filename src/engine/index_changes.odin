// A v2 index.bin remains a read-only base across incremental saves. The changes
// manifest lists only exceptions to that base. Immutable record files are named
// by their payload checksum, so a single manifest rename commits all dependents.
package engine

import "core:encoding/endian"
import "core:fmt"
import "core:hash/xxhash"
import "core:os"
import "core:strings"

INDEX_CHANGES_MAGIC :: u64(0x313047484356444f) // "ODVCHG01"
Index_Change :: enum u8 { Removed, Base_Record, Record }

// A single order fingerprint covers shifted positions after inserting or deleting a file.
index_order_append :: proc(order:u64,path:string) -> u64 {
    return xxhash.XXH64(transmute([]u8)path,order)
}

index_record_name :: proc(id:u64) -> string { return fmt.tprintf("%016x.rec",id) }
index_record_id :: proc(data:[]u8) -> u64 {
    id,_:=endian.get_u64(data[len(data)-8:],.Little)
    return id
}

load_index_record :: proc(cache:^Index_Cache,block:Index_Cache_Block) -> ^Index_File_Record {
    if !block.external { return decode_index_record(block.data) }
    path:=join_path(cache.records_dir,index_record_name(block.record_id))
    data,err:=os.read_entire_file(path,context.allocator)
    if err!=nil || len(data)<8 || index_record_id(data)!=block.record_id { return nil }
    return decode_index_record(data)
}

apply_index_changes :: proc(cache:^Index_Cache,data:[]u8) {
    if len(data)<36 { return }
    body:=data[:len(data)-8]
    if xxhash.XXH64(body)!=index_record_id(data) { return }
    r:=Cache_Reader{data=body,ok=true}
    if cr_u64(&r)!=INDEX_CHANGES_MAGIC || cr_u64(&r)!=cache.base_id { return }
    order:=cr_u64(&r)
    count:=cr_count(&r,6)
    files:=make(map[string]Index_Cache_Block,len(cache.base))
    for name,block in cache.base { files[name]=block }
    for _ in 0..<count {
        name:=string(cr_take(&r,cr_u32(&r))); kind:=cr_u8(&r)
        if !r.ok || name=="" || kind>u8(max(Index_Change)) { return }
        switch Index_Change(kind) {
        case .Removed: delete_key(&files,name)
        case .Base_Record:
            block,known:=cache.base[name]; if !known { return }
            block.size=cr_i64(&r); block.hash=cr_u64(&r); files[name]=block
        case .Record:
            size:=cr_i64(&r); hash:=cr_u64(&r); id:=cr_u64(&r)
            files[name]={size=size,hash=hash,external=true,record_id=id}
        }
    }
    if r.ok && r.at==len(r.data) { cache.files=files; cache.file_order=order }
}

// The caller holds the writer lock. A reader that still has the old manifest
// can rebuild any superseded record from its verified source.
save_index_changes :: proc(s:^Index_State,cache:^Index_Cache,path:string,blocks:[][]u8,owner:Project_Root) -> string {
    live:=make(map[string]bool,len(blocks))
    keep:=make(map[string]bool)
    changes:Cache_Writer; count:=0; order:u64
    write_change :: proc(w:^Cache_Writer,name:string,kind:Index_Change) {
        cw_u32(w,len(name)); append(&w.body,..transmute([]u8)name); cw_u8(w,u8(kind))
    }
    for data,i in blocks {
        build:=&s.builds[i]; src:=build.source; live[src.path]=true
        order=index_order_append(order,src.path)
        base,known:=cache.base[src.path]
        if known && (raw_data(base.data)==raw_data(data) || string(base.data)==string(data)) {
            if base.size!=src.size || base.hash!=src.hash {
                write_change(&changes,src.path,.Base_Record)
                cw_i64(&changes,src.size); cw_u64(&changes,src.hash); count+=1
            }
            continue
        }
        id:=index_record_id(data)
        name:=strings.clone(index_record_name(id))
        if name not_in keep {
            record_path:=join_path(cache.records_dir,name)
            old:=cache.files[src.path]
            reused:=old.external && old.record_id==id && build.record!=nil && raw_data(build.record.encoded)==raw_data(data)
            // Re-create a missing or corrupt record even when its name is unchanged.
            present:=reused && os.exists(record_path)
            if !present {
                prior,err:=os.read_entire_file(record_path,context.allocator)
                present=err==nil && string(prior)==string(data)
            }
            if !present {
                if err:=write_metadata_file(record_path,data,owner=owner); err!="" { return err }
            }
            keep[name]=true
        }
        write_change(&changes,src.path,.Record)
        cw_i64(&changes,src.size); cw_u64(&changes,src.hash); cw_u64(&changes,id); count+=1
    }
    for name in cache.base {
        if name not_in live { write_change(&changes,name,.Removed); count+=1 }
    }
    manifest:=cat(path,".changes")
    if count==0 && order==cache.base_order {
        if os.exists(manifest) {
            if !remove_metadata(manifest,owner) { return "Cannot clear index changes." }
        }
    } else {
        w:Cache_Writer
        cw_u64(&w,INDEX_CHANGES_MAGIC); cw_u64(&w,cache.base_id); cw_u64(&w,order); cw_u32(&w,count)
        append(&w.body,..changes.body[:]); cw_u64(&w,xxhash.XXH64(w.body[:]))
        if err:=write_metadata_file(manifest,w.body[:],owner=owner); err!="" { return err }
    }
    clean_index_records(cache.records_dir,keep,owner)
    return ""
}

clean_index_records :: proc(dir:string,keep:map[string]bool,owner:Project_Root) {
    if !os.exists(dir) || validate_plain_path(dir)!="" { return }
    entries,err:=os.read_all_directory_by_path(dir,context.allocator); if err!=nil { return }
    for entry in entries {
        name:=entry.name
        if entry.type!=.Regular || len(name)!=20 || !strings.has_suffix(name,".rec") || name in keep { continue }
        valid:=true
        for c in name[:16] { if !(c>='0' && c<='9' || c>='a' && c<='f') { valid=false; break } }
        if valid { _=remove_metadata(entry.fullpath,owner) }
    }
}
