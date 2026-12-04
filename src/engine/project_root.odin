package engine

import "core:fmt"
import "core:os"
import "core:path/filepath"

// The editor owns one open directory handle until all its workers retire.
// Pinning the object prevents inode/file-ID reuse after deletion. A zero
// value is for standalone writers (CLI, initial creation and OS settings).
Project_Root :: struct {
    path:string,
    handle:Directory_Handle,
}

ROOT_CHANGED :: "The open project folder is missing, inaccessible or replaced. Restore the original folder and retry, or reopen a project."

capture_project_root :: proc(path:string) -> Project_Root {
    return {path,open_root_handle(path,false)}
}

release_project_root :: proc(owner:^Project_Root) {
    close_directory_handle(owner.handle)
    owner^={}
}

project_root_current :: proc(owner:Project_Root) -> bool {
    if owner.path=="" { return true }
    current:=open_root_handle(owner.path,false)
    defer close_directory_handle(current)
    return same_directory_handle(owner.handle,current)
}

// On Windows hold a no-delete handle across mutation. On POSIX all
// mutations use *at calls relative to a directory reached from the pinned fd.
metadata_parent :: proc(owner:Project_Root,path:string,create:bool) -> (Directory_Handle,string) {
    context.allocator=context.temp_allocator
    if owner.path!="" {
        if !path_is_within(metadata_dir(owner.path),path) { return {},ROOT_CHANGED }
        when ODIN_OS==.Windows {
            current:=open_root_handle(owner.path,true)
            if !same_directory_handle(owner.handle,current) {
                close_directory_handle(current)
                return {},ROOT_CHANGED
            }
            return current,""
        } else {
            if !project_root_current(owner) { return {},ROOT_CHANGED }
            return open_metadata_parent(owner,filepath.dir(path),create)
        }
    }
    return {},""
}

open_metadata_lock :: proc(path:string,owner:Project_Root) -> (^os.File,string) {
    if err:=validate_plain_path(path); err!="" { return nil,err }
    dir,err:=metadata_parent(owner,path,true)
    if err!="" { return nil,err }
    defer close_directory_handle(dir)
    when ODIN_OS!=.Windows {
        if dir!={} { return open_metadata_at(dir,filepath.base(path),false) }
    }
    if failure:=os.make_directory_all(filepath.dir(path)); failure!=nil && failure!=.Exist {
        return nil,fmt.aprintf("Cannot create the directory for %s: %v",path,failure)
    }
    file,failure:=os.open(path,{.Read,.Write,.Create})
    if failure!=nil { return nil,fmt.aprintf("Cannot open %s: %v",path,failure) }
    return file,""
}

remove_metadata :: proc(path:string,owner:Project_Root) -> bool {
    dir,err:=metadata_parent(owner,path,false)
    if err!="" { return false }
    defer close_directory_handle(dir)
    when ODIN_OS!=.Windows {
        if dir!={} { return remove_metadata_at(dir,filepath.base(path)) }
    }
    failure:=os.remove(path)
    return failure==nil || failure==.Not_Exist
}
