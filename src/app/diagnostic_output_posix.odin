#+build !windows
package main

import "core:os"
import "core:strings"
import "core:sys/posix"

output_identity :: proc(path:string,destination:bool)->(string,string) {
    if destination {
        info,err:=os.lstat(path,context.temp_allocator)
        if err==.Not_Exist { return path,"" }
        if err!=nil || info.type!=.Regular { return "","Output must be a regular file." }
        stat:posix.stat_t
        if posix.lstat(strings.clone_to_cstring(path,context.temp_allocator),&stat)!=.OK || stat.st_nlink!=1 {
            return "","Cannot verify output or destination has multiple hard links."
        }
    }
    return path,""
}
