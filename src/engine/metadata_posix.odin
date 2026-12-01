#+build !windows
package engine

import "core:fmt"
import "core:os"
import "core:sys/posix"

publish_missing_metadata :: proc(tmp,path:string) -> string {
    if err:=os.link(tmp,path); err!=nil && err!=.Exist { return fmt.aprintf("Cannot restore %s: %v",path,err) }
    return ""
}

// Released on close. The lock file itself is never replaced.
lock_metadata_file :: proc(file:^os.File) -> bool {
    lock:=posix.flock{l_type=.WRLCK}
    return posix.fcntl(posix.FD(os.fd(file)),.SETLKW,&lock)==0
}
