package engine

import "core:os"
import "core:strconv"
import "core:strings"

memory_host_mib :: proc()->int {
    read_number :: proc(path,prefix:string)->(int,bool) {
        f,err:=os.open(path)
        if err!=nil { return 0,false }
        defer os.close(f)
        buf:[4096]u8
        n,_:=os.read(f,buf[:])
        if n<=0 { return 0,false }
        data:=string(buf[:n])
        at:=strings.index(data,prefix) if prefix!="" else 0
        if at<0 { return 0,false }
        digits:=strings.trim_space(data[at+len(prefix):])
        end:=0
        for end<len(digits) && digits[end]>='0' && digits[end]<='9' { end+=1 }
        if end==0 { return 0,false }
        return strconv.parse_int(digits[:end])
    }
    kb,ok:=read_number("/proc/meminfo","MemAvailable:")
    if !ok { return 0 }
    available:=kb>>10
    if cap_bytes,bounded:=read_number("/sys/fs/cgroup/memory.max",""); bounded {
        used,known:=read_number("/sys/fs/cgroup/memory.current","")
        if !known { return 0 }
        available=min(available,max(0,cap_bytes-used)>>20)
    }
    return available
}
