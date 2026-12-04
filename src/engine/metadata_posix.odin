#+build !windows
package engine

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"

publish_missing_metadata :: proc(tmp,path:string,require_new:bool) -> string {
    if err:=os.link(tmp,path); err!=nil {
        if err==.Exist && !require_new { return "" }
        return fmt.aprintf("Cannot restore %s: %v",path,err)
    }
    return ""
}

// Released on close. The lock file itself is never replaced.
lock_metadata_file :: proc(file:^os.File) -> bool {
    lock:=posix.flock{l_type=.WRLCK}
    return posix.fcntl(posix.FD(os.fd(file)),.SETLKW,&lock)==0
}

// macOS reaches /tmp and $TMPDIR through /private symlinks, which project
// paths reject. Use the resolved directory instead.
resolve_temporary_directory :: proc(directory:string) -> string {
    resolved:=posix.realpath(strings.clone_to_cstring(directory,context.temp_allocator))
    if resolved==nil { return directory }
    defer posix.free(resolved)
    return strings.clone(string(resolved))
}
