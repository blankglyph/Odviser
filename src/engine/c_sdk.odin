package engine

import "core:os"
import "core:strconv"
import "core:strings"

// These layout readers are independent of Windows APIs so fixture tests
// can exercise SDK selection on every host.
c_sdk_version :: proc(name:string) -> (version:[4]uint,valid:bool) {
    parts:=strings.split(name,".",context.temp_allocator)
    if len(parts)<2 || len(parts)>len(version) { return }
    for part,i in parts {
        if part=="" { return }
        for ch in part { if ch<'0' || ch>'9' { return } }
        number,ok:=strconv.parse_uint(part,10)
        if !ok { return }
        version[i]=number
    }
    return version,true
}

c_newest_sdk :: proc(base,required:string) -> (result:string) {
    if !os.is_directory(base) { return }
    dir,err:=os.open(base)
    if err!=nil { return }
    defer os.close(dir)
    it:=os.read_directory_iterator_create(dir); defer os.read_directory_iterator_destroy(&it)
    best:[4]uint
    for item in os.read_directory_iterator(&it) {
        if item.type!=.Directory { continue }
        version,valid:=c_sdk_version(item.name)
        if !valid || !os.is_directory(join_path(base,item.name,required)) { continue }
        for number,i in version {
            if number==best[i] { continue }
            if number>best[i] { best=version; result=strings.clone(item.name) }
            break
        }
    }
    return
}

c_windows_sdk :: proc(host:^C_Host_Includes,root,requested:string) {
    if !os.is_absolute_path(root) { return }
    base:=join_path(root,"Include")
    version:=strings.trim_right(requested,"/\\")
    if version=="" { version=c_newest_sdk(base,"um") }
    if _,valid:=c_sdk_version(version); !valid { return }
    for part in ([]string{"ucrt","shared","um","winrt","cppwinrt"}) {
        c_host_dir(host,join_path(base,version,part))
    }
}

c_msvc_headers :: proc(host:^C_Host_Includes,vc:string) {
    if !os.is_absolute_path(vc) { return }
    base:=join_path(vc,"Tools","MSVC")
    version:=""
    path:=join_path(vc,"Auxiliary","Build","Microsoft.VCToolsVersion.default.txt")
    if info,err:=os.stat(path,context.temp_allocator); err==nil && info.type==.Regular && info.size<=256 {
        if bytes,read_err:=os.read_entire_file(path,context.temp_allocator); read_err==nil {
            version=strings.trim_space(string(bytes))
        }
    }
    if _,valid:=c_sdk_version(version); !valid || !os.is_directory(join_path(base,version,"include")) {
        version=c_newest_sdk(base,"include")
    }
    if version!="" { c_host_dir(host,join_path(base,version,"include")) }
}
