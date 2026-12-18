package engine

import "base:runtime"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strings"

// A package's name need not resemble any of its headers. Ask the installed
// tool for its metadata search path and read Cflags there in one pass. This
// also keeps an unrelated module with broken Requires from hiding others.
c_pc_expand :: proc(value:string,vars:map[string]string) -> string {
    text:=value
    for _ in 0..<32 {
        before,marker,tail:=strings.partition(text,"${")
        if marker=="" { return text }
        key,end,after:=strings.partition(tail,"}")
        part,found:=vars[key]
        if end=="" || !found || len(before)+len(part)+len(after)>8192 { return "" }
        text=cat(before,part,after)
    }
    return ""
}

c_pc_includes :: proc(data,dir:string) -> []string {
    vars:map[string]string
    vars["pcfiledir"]=dir
    dirs:[dynamic]string
    text:=data
    for line in strings.split_lines_iterator(&text) {
        value:=strings.trim_space(line)
        if value=="" || value[0]=='#' { continue }
        key,sep,rhs:=strings.partition(value,"=")
        if sep!="" && !strings.contains(key,":") {
            if len(vars)>256 { return nil }
            vars[strings.trim_space(key)]=strings.trim_space(rhs)
            continue
        }
        key,sep,rhs=strings.partition(value,":")
        if sep=="" || !strings.equal_fold(strings.trim_space(key),"Cflags") { continue }
        // Split before expanding variables so a prefix containing spaces
        // stays one include path. Never forward any other compiler options.
        words,ok:=c_command_words(rhs)
        if !ok { continue }
        for i:=0; i<len(words); i+=1 {
            word:=words[i]
            if word=="-isystem" || word=="-I" {
                i+=1
                if i>=len(words) { break }
                word=words[i]
            } else if strings.has_prefix(word,"-I") { word=word[2:] }
            else { continue }
            path:=c_pc_expand(word,vars)
            if os.is_absolute_path(path) { append(&dirs,path) }
        }
    }
    return dirs[:]
}

c_pkg_config :: proc(p:^C_Probes,host:^C_Host_Includes) {
    defaults:=os.get_env("PKG_CONFIG_LIBDIR",context.temp_allocator)
    if defaults=="" {
        for tool in ([]string{"pkg-config","pkgconf"}) {
            defaults=strings.trim_space(c_probe(p,c_tool(p,tool),{"--variable=pc_path","pkg-config"}))
            if defaults!="" { break }
        }
    }
    c_read_pc_paths(p.inputs,host,os.get_env("PKG_CONFIG_PATH",context.temp_allocator),defaults)
}

c_read_pc_paths :: proc(inputs:^C_Inputs,host:^C_Host_Includes,override,defaults:string) {
    heap:=runtime.heap_allocator()
    scratch:mem.Dynamic_Arena
    mem.dynamic_arena_init(&scratch,heap,heap); defer mem.dynamic_arena_destroy(&scratch)
    temp:=mem.dynamic_arena_allocator(&scratch)
    seen:map[string]bool
    for list in ([]string{override,defaults}) {
        paths,_:=os.split_path_list(list,context.temp_allocator)
        for path in paths {
            if !os.is_absolute_path(path) || !os.is_directory(path) { continue }
            dir,err:=os.open(path)
            if err!=nil { continue }
            defer os.close(dir)
            it:=os.read_directory_iterator_create(dir); defer os.read_directory_iterator_destroy(&it)
            for item in os.read_directory_iterator(&it) {
                if inputs.job!=nil && is_stopping(inputs.job) { return }
                if !strings.has_suffix(item.name,".pc") || item.name in seen { continue }
                if item.type!=.Regular && item.type!=.Symlink { continue }
                if len(seen)>=4096 { return }
                seen[strings.clone(item.name)]=true
                mem.dynamic_arena_reset(&scratch)
                roots:[]string
                {
                    context.allocator=temp
                    file:=join_path(path,item.name)
                    info,stat_err:=os.stat(file,temp)
                    if stat_err!=nil || info.type!=.Regular || info.size>64*1024 { continue }
                    bytes,read_err:=os.read_entire_file(file,temp)
                    if read_err!=nil { continue }
                    roots=c_pc_includes(string(bytes),filepath.dir(file))
                }
                for root in roots { c_host_dir(host,root) }
            }
        }
    }
}
