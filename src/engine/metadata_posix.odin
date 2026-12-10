#+build !windows
package engine

import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"

Directory_Handle :: struct { fd:posix.FD, valid:bool }

open_root_handle :: proc(path:string,writing:bool) -> Directory_Handle {
    fd:=posix.open(strings.clone_to_cstring(path,context.temp_allocator),{.DIRECTORY,.NOFOLLOW,.CLOEXEC})
    if fd<0 { return {} }
    return {fd,true}
}

close_directory_handle :: proc(h:Directory_Handle) { if h.valid { posix.close(h.fd) } }

same_directory_handle :: proc(a,b:Directory_Handle) -> bool {
    left,right:posix.stat_t
    return a.valid && b.valid && posix.fstat(a.fd,&left)==.OK && posix.fstat(b.fd,&right)==.OK &&
           left.st_dev==right.st_dev && left.st_ino==right.st_ino
}

open_metadata_parent :: proc(owner:Project_Root,path:string,create:bool) -> (Directory_Handle,string) {
    rel,ok:=relative_path(owner.path,path)
    if !ok { return {},ROOT_CHANGED }
    fd:=owner.handle.fd
    for part in strings.split(rel,"/") {
        if part=="" || part=="." || part==".." {
            if fd!=owner.handle.fd { posix.close(fd) }
            return {},ROOT_CHANGED
        }
        name:=strings.clone_to_cstring(part,context.temp_allocator)
        flags :: posix.O_Flags{.DIRECTORY,.NOFOLLOW,.CLOEXEC}
        next:=posix.openat(fd,name,flags)
        if next<0 && create && posix.get_errno()==.ENOENT {
            posix.mkdirat(fd,name,{.IRUSR,.IWUSR,.IXUSR,.IRGRP,.IXGRP,.IROTH,.IXOTH})
            next=posix.openat(fd,name,flags)
        }
        if fd!=owner.handle.fd { posix.close(fd) }
        if next<0 { return {},"Cannot open the project's metadata directory." }
        fd=next
    }
    return {fd,true},""
}

open_metadata_at :: proc(dir:Directory_Handle,name:string,temporary:bool) -> (^os.File,string) {
    flags:=posix.O_Flags{.RDWR,.CREAT,.CLOEXEC,.NOFOLLOW}
    if temporary { flags+= {.EXCL} }
    fd:=posix.openat(dir.fd,strings.clone_to_cstring(name,context.temp_allocator),flags,{.IRUSR,.IWUSR})
    if fd<0 { return nil,fmt.aprintf("Cannot create %s: %v",name,posix.get_errno()) }
    return os.new_file(uintptr(fd),name),""
}

remove_metadata_at :: proc(dir:Directory_Handle,name:string) -> bool {
    return posix.unlinkat(dir.fd,strings.clone_to_cstring(name,context.temp_allocator),{})==.OK || posix.get_errno()==.ENOENT
}

publish_metadata_at :: proc(dir:Directory_Handle,tmp,path:string,replace_existing,require_new:bool) -> string {
    src:=strings.clone_to_cstring(tmp,context.temp_allocator)
    dst:=strings.clone_to_cstring(path,context.temp_allocator)
    if require_new || !replace_existing {
        if posix.linkat(dir.fd,src,dir.fd,dst,{})==.OK { return "" }
        if posix.get_errno()==.EEXIST && !require_new { return "" }
    } else if posix.renameat(dir.fd,src,dir.fd,dst)==.OK { return "" }
    return fmt.aprintf("Cannot publish %s: %v",path,posix.get_errno())
}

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

try_lock_memory_cache :: proc(file:^os.File)->bool {
    lock:=posix.flock{l_type=.WRLCK}
    return posix.fcntl(posix.FD(os.fd(file)),.SETLK,&lock)==0
}
