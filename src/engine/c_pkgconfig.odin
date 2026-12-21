package engine

import "base:runtime"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:slice"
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

// Recognize only a literal first prerequisite compiled with $< and one
// pkg-config module. No Make expansion, command execution or project flags.
c_make_packages :: proc(inputs:^C_Inputs,host:^C_Host_Includes) {
    root:=inputs.catalog.root
    path:=join_path(root,"Makefile")
    if validate_plain_path(path)!="" { return }
    info,err:=os.stat(path,context.temp_allocator)
    if err!=nil || info.type!=.Regular || info.size>1024*1024 { return }
    data,read_err:=os.read_entire_file(path,context.temp_allocator)
    if read_err!=nil { return }
    text:=string(data)
    file:string
    for line in strings.split_lines_iterator(&text) {
        if !strings.has_prefix(line,"\t") {
            file=""
            target,sep,deps:=strings.partition(line,":")
            if sep=="" || strings.contains_any(target,"#=%$") { continue }
            words:=strings.fields(deps,context.temp_allocator)
            if len(words)>0 && strings.has_suffix(words[0],".c") {
                candidate:=canonical_path(join_path(root,words[0]))
                if candidate in inputs.files { file=candidate }
            }
            continue
        }
        if file=="" { continue }
        recipe,_,_:=strings.partition(line,"#")
        words:=strings.fields(recipe,context.temp_allocator)
        if !slice.contains(words,"$<") { continue }
        switch words[0] {
        case "$(CC)","cc","gcc","clang":
        case: continue
        }
        _,start,rest:=strings.partition(recipe,"$$(pkg-config ")
        flags,end,tail:=strings.partition(rest,")")
        if start=="" || end=="" || strings.contains(tail,"$$(pkg-config ") { continue }
        args:=strings.fields(flags,context.temp_allocator)
        if len(args)<2 || len(args)>3 || args[0]!="--cflags" || len(args)==3 && args[1]!="--libs" { continue }
        name:=args[len(args)-1]
        if strings.has_prefix(name,"-") || strings.contains_any(name,"$/\\") { continue }
        if previous,seen:=host.unit_package[file]; seen && previous!=name {
            host.unit_package[file]=""
            continue
        }
        module:=strings.clone(name)
        host.unit_package[file]=module
        host.package_dirs[module]=nil
    }
}

c_read_pc_paths :: proc(inputs:^C_Inputs,host:^C_Host_Includes,override,defaults:string) {
    c_make_packages(inputs,host)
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
                module:=strings.trim_suffix(item.name,".pc")
                dirs,wanted:=host.package_dirs[module]
                for root in roots {
                    if path:=c_host_dir(host,root); wanted && path!="" { dirs[path]=true }
                }
                if wanted { host.package_dirs[strings.clone(module)]=dirs }
            }
        }
    }
}
