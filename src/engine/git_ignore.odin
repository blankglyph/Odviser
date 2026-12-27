package engine

import "base:runtime"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"

// Published once per index. Keys are complete files or whole subtrees.
// An empty snapshot also represents an opt-in or an unavailable Git.
Git_Ignore :: struct { paths:map[string]bool, unavailable:bool }

git_path_key :: proc(path:string) -> string {
    when ODIN_OS==.Windows { return strings.to_lower(replace_text(path,"\\","/")) }
    else { return path }
}

git_ignored :: proc(ignore:^Git_Ignore,path:string) -> bool {
    if ignore==nil || len(ignore.paths)==0 { return false }
    context.allocator=context.temp_allocator
    key:=git_path_key(path)
    for len(key)>0 {
        if ignore.paths[key] { return true }
        i:=strings.last_index_byte(key,'/')
        if i<0 { break }
        key=key[:i]
    }
    return false
}

same_git_ignore :: proc(a,b:^Git_Ignore) -> bool {
    if a==nil || b==nil { return a==b }
    if a.unavailable!=b.unavailable { return false }
    if len(a.paths)!=len(b.paths) { return false }
    for key in a.paths { if !b.paths[key] { return false } }
    return true
}

// Use Git's own matching for nested rules, negation and tracked exceptions.
// --directory lets Git report an ignored output tree as a single entry.
load_git_ignore :: proc(root:string,scope:Analysis_Exclusions,job:^Job=nil,stop:^bool=nil) -> ^Git_Ignore {
    result:=new(Git_Ignore)
    if scope.include_git_ignored { return result }
    allocator:=context.allocator
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena,runtime.heap_allocator(),runtime.heap_allocator()); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    context.temp_allocator=context.allocator
    base:=canonical_path(root)
    worktree:=false
    for dir:=base; dir!=""; {
        metadata:=join_path(dir,".git")
        if os.is_file(metadata) || os.is_file(join_path(metadata,"HEAD")) {
            if validate_plain_path(metadata)!="" { result.unavailable=true; return result }
            worktree=true
            break
        }
        parent:=filepath.dir(dir)
        if parent==dir { break }
        dir=parent
    }
    if !worktree && !os.is_file(join_path(base,".gitignore")) { return result }
    result.unavailable=true
    catalog:=Catalog{root=base}
    inputs:=C_Inputs{catalog=&catalog,job=job}
    probes:=c_probes(&inputs)
    git:=c_tool(&probes,"git")
    if git=="" { return result }
    args:[dynamic]string
    append(&args,"--no-optional-locks","-c","core.fsmonitor=false","-C",base)
    temporary:string
    defer if temporary!="" { _=os.remove_all(temporary) }
    if !worktree {
        // A standalone source export may still have a .gitignore. Give Git
        // an empty index outside the project without creating a .git there.
        dir,err:=os.make_directory_temp("","odviser-ignore-*",context.allocator)
        if err!=nil { return result }
        temporary=dir
        _=c_probe(&probes,git,{"init","-q","--bare","--template=",dir},stop=stop)
        append(&args,cat("--git-dir=",dir),cat("--work-tree=",base))
    }
    append(&args,"ls-files","-z","--others","--ignored","--directory","--exclude-standard","--",".")
    ok:bool
    output:=c_probe(&probes,git,args[:],max_bytes=16*1024*1024,stop=stop,success=&ok)
    if !ok { return result }
    result.unavailable=false
    prefix:=cat(strings.trim_right(base,"/"),"/")
    context.allocator=allocator
    for name in strings.split_iterator(&output,"\x00") {
        // Opening an ignored folder itself explicitly selects it as a project.
        if name=="" || name=="./" || strings.has_prefix(name,".odviser/") { continue }
        if job!=nil && is_stopping(job) || stop!=nil && sync.atomic_load(stop) { break }
        key:=git_path_key(cat(prefix,strings.trim_right(name,"/")))
        result.paths[key]=true
    }
    return result
}
