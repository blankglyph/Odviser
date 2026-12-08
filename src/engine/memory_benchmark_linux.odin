package engine

import "core:os"
import "core:strings"
import "core:strconv"

bench_resident :: proc() -> int {
    file,err:=os.open("/proc/self/status")
    if err!=nil { return 0 }
    defer os.close(file)
    buffer:[8192]u8
    n,_:=os.read(file,buffer[:])
    for line in strings.split(string(buffer[:n]),"\n") {
        if strings.has_prefix(line,"VmRSS:") {
            fields:=strings.fields(line)
            if len(fields)>=2 { kb,_:=strconv.parse_int(fields[1]); return kb*1024 }
        }
    }
    return 0
}
