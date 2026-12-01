package tracking

import "core:crypto/sha2"
import "core:encoding/hex"
import "core:fmt"
import "core:mem"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "base:runtime"

FORMAT :: "odviser.tracking/1"
Record :: struct {
    kind, file, procedure, pointer:string,
    line,column:int,
    size,alignment:int `json:",omitempty"`,
    mode,err:string `json:",omitempty"`,
}
Snapshot :: struct {
    format,run,tracker,checkpoint,target:string,
    defines:[]string,
    sources:map[string]string, // portable source path -> SHA-256 of the compiled bytes
    records:[dynamic]Record,
}
source_hash :: proc(bytes:[]u8)->string {
    h:sha2.Context_256; sha2.init_256(&h); sha2.update(&h,bytes)
    digest:[32]u8; sha2.final(&h,digest[:]); return string(hex.encode(digest[:]))
}

location_record :: proc(root,kind:string,loc:runtime.Source_Code_Location,pointer:rawptr)->Record {
    file:=loc.file_path
    if file!="" {
        if relative,err:=filepath.rel(root,file,context.temp_allocator); err==nil { file=relative }
        file,_=strings.replace_all(file,"\\","/",context.temp_allocator)
    }
    return {kind=kind,file=strings.clone(file),line=int(loc.line),column=int(loc.column),
            procedure=strings.clone(loc.procedure),pointer=fmt.aprintf("%p",pointer)}
}

// Capture into an allocator independent of the tracker and its wrappers.
// The returned records and formatted fields live in output.
capture :: proc(t:^mem.Tracking_Allocator,root:string,output:mem.Allocator)->[dynamic]Record {
    context.allocator=output
    records:=make([dynamic]Record,output)
    sync.mutex_guard(&t.mutex)
    for _,entry in t.allocation_map {
        if entry.memory==nil { continue }
        r:=location_record(root,"outstanding",entry.location,entry.memory)
        r.size=entry.size; r.alignment=entry.alignment
        r.mode=fmt.aprintf("%v",entry.mode); r.err=fmt.aprintf("%v",entry.err)
        append(&records,r)
    }
    for entry in t.bad_free_array {
        append(&records,location_record(root,"bad_free",entry.location,entry.memory))
    }
    return records
}
