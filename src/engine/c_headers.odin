package engine

import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"

// One search per index. Share header lookups, never inferred flags, between
// translation units. A refresh rechecks both successful and failed lookups.
C_Header_Match :: struct { dir:string, ambiguous,framework,host_ambiguity:bool }
C_Header_Search :: struct {
    local,ignored:map[string][dynamic]string,
    ignored_dirs:[dynamic]string,
    host:C_Host_Includes,
    dirs,visited:map[string]bool,
    results:map[string]C_Header_Match,
    ready,fallback_ready:bool,
}

c_header_key :: proc(name:string) -> string {
    when ODIN_OS==.Windows { return strings.to_lower(name) }
    else { return name }
}

c_header_name :: proc(name:string) -> bool {
    switch filepath.ext(name) {
    case ".h",".inc",".hpp",".hh",".inl": return true
    }
    return false
}

// Use the preprocessor's actual failure, including macro-expanded names and
// transitive includes. Never use absolute paths or parent traversal as probes.
c_missing_header :: proc(message:string) -> string {
    message:=strings.trim_suffix(message,` with <angled> include; use "quotes" instead`)
    suffix :: "' file not found"
    if !strings.has_prefix(message,"'") || !strings.has_suffix(message,suffix) || len(message)<=1+len(suffix) { return "" }
    name:=message[1:len(message)-len(suffix)]
    if !c_header_name(name) || strings.contains_any(name,"\\:\x00\r\n") { return "" }
    for part in strings.split(name,"/",context.temp_allocator) {
        if part=="" || part=="." || part==".." { return "" }
    }
    return name
}

// Package sources typically keep C headers in include/ or src/.
c_package_dirs :: proc(search:^C_Header_Search,base:string) {
    for leaf in ([]string{"include","src"}) {
        c_host_dir(&search.host,join_path(base,leaf))
    }
}

// Only list the immediate children of known include/collection roots.
// Probe individual filenames beneath these directories, without crawling
// system trees or adding external files to the project's navigation scope.
c_include_tree :: proc(inputs:^C_Inputs,base:string,packages:=false) {
    search:=inputs.search
    if !os.is_absolute_path(base) || !os.is_directory(base) { return }
    root:=canonical_path(base)
    if filepath.dir(root)==root { return }
    if !packages {
        if root in search.visited { return }
        search.visited[root]=true
    }
    if packages { c_host_dir(&search.host,root); c_package_dirs(search,root) }
    else { search.dirs[root]=true }
    // Some packages split public headers and generated configuration
    // between PREFIX/include/PKG and PREFIX/lib/PKG/include.
    libraries:[dynamic]string
    when ODIN_OS!=.Windows {
        if !packages && filepath.base(root)=="include" {
            for leaf in ([]string{"lib","lib64"}) {
                path,err:=os.get_absolute_path(join_path(filepath.dir(root),leaf),context.temp_allocator)
                if err==nil && !slice.contains(libraries[:],path) { append(&libraries,path) }
            }
        }
    }
    dir,err:=os.open(root)
    if err!=nil { return }
    defer os.close(dir)
    it:=os.read_directory_iterator_create(dir)
    defer os.read_directory_iterator_destroy(&it)
    for item in os.read_directory_iterator(&it) {
        if inputs.job!=nil && is_stopping(inputs.job) { return }
        if item.type!=.Directory && item.type!=.Symlink { continue }
        if strings.has_prefix(item.name,".") || catalog_skip_directory(item.name) { continue }
        child:=join_path(root,item.name)
        if item.type==.Symlink && !os.is_directory(child) { continue }
        if packages { c_host_dir(&search.host,child); c_package_dirs(search,child) }
        else { search.dirs[child]=true }
        for lib in libraries {
            path:=join_path(lib,item.name,"include")
            if os.is_directory(path) { search.dirs[path]=true }
        }
    }
}

// Last resort for installations with no usable tool or package metadata.
c_environment_include :: proc(key,path:string) -> string {
    if !os.is_absolute_path(path) { return "" }
    switch key {
    case "CMAKE_PREFIX_PATH": return join_path(path,"include")
    case "PKG_CONFIG_PATH","PKG_CONFIG_LIBDIR":
        dir:=absolute_path(path)
        if filepath.base(dir)!="pkgconfig" { return "" }
        parent:=filepath.dir(dir)
        switch filepath.base(parent) {
        case "lib","lib64","share": return join_path(filepath.dir(parent),"include")
        }
        return ""
    }
    return path
}

c_fallback_includes :: proc(inputs:^C_Inputs) {
    inputs.search.fallback_ready=true
    for root in inputs.search.host.prefixes { c_include_tree(inputs,root) }
    for key in ([]string{"CPATH","C_INCLUDE_PATH","INCLUDE","CMAKE_PREFIX_PATH","PKG_CONFIG_PATH","PKG_CONFIG_LIBDIR"}) {
        paths,_:=os.split_path_list(os.get_env(key,context.temp_allocator),context.temp_allocator)
        for path in paths {
            dir:=c_environment_include(key,path)
            if dir!="" { c_include_tree(inputs,dir) }
        }
    }
    when ODIN_OS!=.Windows {
        c_include_tree(inputs,"/usr/include")
        c_include_tree(inputs,"/usr/local/include")
        when ODIN_OS==.Darwin { c_include_tree(inputs,"/opt/homebrew/include") }
    }
}

c_match_in_dirs :: proc(inputs:^C_Inputs,dirs:map[string]bool,name:string,framework:=false) -> (match:C_Header_Match) {
    relative:=name
    if framework {
        kit,slash,header:=strings.partition(name,"/")
        if slash=="" { return }
        relative=join_path(cat(kit,".framework"),"Headers",header)
    }
    for dir in dirs {
        if inputs.job!=nil && is_stopping(inputs.job) { return {} }
        file,_:=filepath.join({dir,relative},context.temp_allocator)
        if !os.is_file(file) { continue }
        if path_is_within(inputs.catalog.root,file) && !c_source_allowed(inputs,file) { continue }
        if match.dir!="" && !same_path(match.dir,dir) {
            // Homebrew can expose the same file via both prefix/include
            // and a formula's opt link. Prefer a stable spelling in reports.
            other,_:=filepath.join({match.dir,relative},context.temp_allocator)
            resolved,err:=os.get_absolute_path(file,context.temp_allocator)
            previous,other_err:=os.get_absolute_path(other,context.temp_allocator)
            if err!=nil || other_err!=nil || !same_path(resolved,previous) { return {ambiguous=true} }
            if dir>match.dir { continue }
        }
        match={dir=dir,framework=framework}
    }
    return
}

c_match_local_header :: proc(inputs:^C_Inputs,files:[]string,suffix:string) -> (match:C_Header_Match) {
    for file in files {
        if !strings.has_suffix(c_header_key(file),suffix) || !c_source_allowed(inputs,file) { continue }
        dir:=file[:len(file)-len(suffix)]
        if !path_is_within(inputs.catalog.root,dir) { continue }
        if match.dir!="" && !same_path(match.dir,dir) { return {ambiguous=true} }
        match.dir=dir
    }
    return
}

c_find_header :: proc(inputs:^C_Inputs,name:string) -> (match:C_Header_Match) {
    search:=inputs.search
    if cached,ok:=search.results[name]; ok { return cached }
    defer search.results[name]=match
    key:=c_header_key(filepath.base(name))
    suffix:=c_header_key(cat("/",name))
    match=c_match_local_header(inputs,search.local[key][:],suffix)
    if match.dir!="" || match.ambiguous { return }
    // Only search ignored output trees when a real include is missing.
    // Scan once for headers, keeping visible matches ahead of generated
    // ones regardless of the order in which translation units finish.
    for dir in search.ignored_dirs {
        if inputs.job!=nil && is_stopping(inputs.job) { return {} }
        c_discover(inputs,dir,nil,headers_only=true)
    }
    clear(&search.ignored_dirs)
    match=c_match_local_header(inputs,search.ignored[key][:],suffix)
    if match.dir!="" || match.ambiguous { return }
    if !search.ready {
        search.ready=true
        c_discover_host(inputs)
    }
    // Exact compiler and package paths outrank guesses made by walking
    // installation prefixes. Never break a tie by directory iteration order.
    match=c_match_in_dirs(inputs,search.host.dirs,name)
    match.host_ambiguity=match.ambiguous
    if match.dir!="" || match.ambiguous { return }
    match=c_match_in_dirs(inputs,search.host.frameworks,name,framework=true)
    if match.dir!="" || match.ambiguous { return }
    if !search.fallback_ready { c_fallback_includes(inputs) }
    return c_match_in_dirs(inputs,search.dirs,name)
}

c_retry_header :: proc(inputs:^C_Inputs,unit:^C_Unit,diagnostics:[]Diagnostic) -> bool {
    if inputs.search==nil { return false }
    for &d in diagnostics {
        if d.warning { continue }
        name:=c_missing_header(d.message)
        if name=="" { continue }
        match:=c_find_header(inputs,name)
        // The shared lookup must stay ambiguous for other source files.
        if match.host_ambiguity {
            host:=&inputs.search.host
            if dirs:=host.package_dirs[host.unit_package[unit.file]]; len(dirs)>0 {
                if selected:=c_match_in_dirs(inputs,dirs,name); selected.dir!="" { match=selected }
            }
        }
        if match.ambiguous {
            d.message=cat(d.message," (multiple matching include directories)")
            return false
        }
        if match.dir=="" || slice.contains(unit.arguments,match.dir) { return false }
        // Keep Clang's normal search order intact for all other headers.
        args:=make([]string,len(unit.arguments)+2)
        copy(args,unit.arguments)
        args[len(args)-2]="-iframework" if match.framework else "-idirafter"
        args[len(args)-1]=match.dir
        unit.arguments=args
        return true
    }
    return false
}
