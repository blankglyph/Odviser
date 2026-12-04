package main

import "core:encoding/json"
import "core:os"
import gfx "../desktop"
import e "../engine"

window_placement_path :: proc(settings_root:string) -> string {
    return e.join_path(settings_root,"window.json")
}

load_window_placement :: proc(settings_root:string) -> Maybe(gfx.Window_Placement) {
    if settings_root=="" { return nil }
    context.allocator=context.temp_allocator
    path:=window_placement_path(settings_root)
    if e.validate_plain_path(path)!="" { return nil }
    data,err:=os.read_entire_file(path,context.temp_allocator)
    if err!=nil { return nil }
    placement:gfx.Window_Placement
    if json.unmarshal(data,&placement)!=nil || min(placement.width,placement.height)<=0 { return nil }
    return placement
}

save_window_placement :: proc(settings_root:string,placement:gfx.Window_Placement) -> string {
    if settings_root=="" || min(placement.width,placement.height)<=0 { return "" }
    context.allocator=context.temp_allocator
    path:=window_placement_path(settings_root)
    if err:=e.validate_plain_path(path); err!="" { return err }
    data,err:=json.marshal(placement,allocator=context.temp_allocator)
    if err!=nil { return "Could not encode the window size." }
    return e.write_metadata_file(path,data)
}

