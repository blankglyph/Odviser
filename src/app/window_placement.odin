package main

import "core:encoding/json"
import "core:os"
import gfx "../desktop"
import e "../engine"

window_placement_path :: proc(local_root:string) -> string {
    return e.join_path(e.metadata_dir(local_root),"window.json")
}

load_window_placement :: proc(local_root:string) -> Maybe(gfx.Window_Placement) {
    context.allocator=context.temp_allocator
    path:=window_placement_path(local_root)
    if e.validate_local_output(local_root,path)!="" { return nil }
    data,err:=os.read_entire_file(path,context.temp_allocator)
    if err!=nil { return nil }
    placement:gfx.Window_Placement
    if json.unmarshal(data,&placement)!=nil || min(placement.width,placement.height)<=0 { return nil }
    return placement
}

save_window_placement :: proc(local_root:string,placement:gfx.Window_Placement) -> string {
    if min(placement.width,placement.height)<=0 { return "" }
    context.allocator=context.temp_allocator
    path:=window_placement_path(local_root)
    if err:=e.validate_local_output(local_root,path); err!="" { return err }
    data,err:=json.marshal(placement,allocator=context.temp_allocator)
    if err!=nil { return "Could not encode the window size." }
    return e.write_metadata_file(path,data)
}

