package engine

import "core:os"
import "core:path/filepath"
import "core:strings"

// Only exact search directories enter the first pass. The prefixes also
// identify installation roots worth probing in the conventional fallback.
C_Host_Includes :: struct {
    dirs,frameworks,prefixes:map[string]bool,
    unit_package:map[string]string,
    package_dirs:map[string]map[string]bool,
}

c_host_dir :: proc(host:^C_Host_Includes,path:string,prefix:=false,framework:=false) -> string {
    if !os.is_absolute_path(path) || strings.contains_any(path,"\r\n\x00") || !os.is_directory(path) { return "" }
    // Collapse aliases such as lib and lib64 so one package cannot cause
    // a spurious ambiguity by appearing under two physical path spellings.
    dir,err:=os.get_absolute_path(path,context.allocator)
    if err!=nil || filepath.dir(dir)==dir { return "" }
    if framework { host.frameworks[dir]=true; return dir }
    host.dirs[dir]=true
    if prefix { host.prefixes[dir]=true }
    return dir
}

c_compiler_search :: proc(host:^C_Host_Includes,output:string) {
    text:=output
    reading:=false
    for line in strings.split_lines_iterator(&text) {
        value:=strings.trim_space(line)
        if value=="#include <...> search starts here:" { reading=true; continue }
        if value=="End of search list." { break }
        if !reading || len(line)==0 || (line[0]!=' ' && line[0]!='\t') { continue }
        path:=strings.trim_suffix(value," (framework directory)")
        c_host_dir(host,path,prefix=path==value,framework=path!=value)
    }
}

c_compiler_includes :: proc(p:^C_Probes,host:^C_Host_Includes) {
    // CC may name an installed driver. Never interpret a command line or
    // pass wrapper arguments through to a process started during indexing.
    cc:=os.get_env("CC",context.temp_allocator)
    candidates:=[3]string{"cc","clang","gcc"}
    when ODIN_OS==.Windows { candidates={"clang","gcc","cc"} }
    preferred:=""
    base:=strings.trim_suffix(filepath.base(cc),".exe")
    for name in candidates {
        if base!=name {
            version:=strings.trim_prefix(base,cat(name,"-"))
            if version==base || version=="" || strings.trim(version,"0123456789.")!="" { continue }
        }
        if os.is_absolute_path(cc) { preferred=cc }
        else if cc==filepath.base(cc) { preferred=c_tool(p,base) }
    }
    for i in 0..=len(candidates) {
        exe:=preferred
        if i!=0 {
            exe=c_tool(p,candidates[i-1])
            if exe==preferred { continue }
        }
        if exe=="" { continue }
        before:=len(host.dirs)
        output:=c_probe(p,exe,{"-E","-v","-x","c","-"},stderr=true)
        c_compiler_search(host,output)
        if len(host.dirs)>before { break }
    }
}

c_apple_sdk :: proc(host:^C_Host_Includes,sdk:string) {
    if !os.is_absolute_path(sdk) { return }
    c_host_dir(host,join_path(sdk,"usr","include"),prefix=true)
    c_host_dir(host,join_path(sdk,"System","Library","Frameworks"),framework=true)
}

c_brew_includes :: proc(inputs:^C_Inputs,host:^C_Host_Includes,prefix:string) {
    if !os.is_absolute_path(prefix) { return }
    c_host_dir(host,join_path(prefix,"include"),prefix=true)
    // Keg-only formulae have an active opt link but no prefix/include link.
    opt:=join_path(prefix,"opt")
    if !os.is_directory(opt) { return }
    dir,err:=os.open(opt)
    if err!=nil { return }
    defer os.close(dir)
    it:=os.read_directory_iterator_create(dir); defer os.read_directory_iterator_destroy(&it)
    for item in os.read_directory_iterator(&it) {
        if inputs.job!=nil && is_stopping(inputs.job) { return }
        if (item.type!=.Directory && item.type!=.Symlink) || strings.has_prefix(item.name,".") { continue }
        c_host_dir(host,join_path(opt,item.name,"include"),prefix=true)
    }
}

c_vcpkg_includes :: proc(host:^C_Host_Includes,installed,triplet:string) -> bool {
    if !os.is_absolute_path(installed) || triplet=="" || triplet=="." || triplet==".." ||
       strings.contains_any(triplet,"/\\:") { return false }
    dir:=join_path(installed,triplet,"include")
    if !os.is_directory(dir) { return false }
    c_host_dir(host,dir,prefix=true)
    return true
}

c_vcpkg :: proc(p:^C_Probes,host:^C_Host_Includes) {
    triplet:=os.get_env("VCPKG_DEFAULT_TRIPLET",context.temp_allocator)
    if triplet=="" {
        arch:="x64"
        when ODIN_ARCH==.arm64 { arch="arm64" }
        else when ODIN_ARCH==.i386 { arch="x86" }
        system:="linux"
        when ODIN_OS==.Windows { system="windows" }
        else when ODIN_OS==.Darwin { system="osx" }
        triplet=cat(arch,"-",system)
    }
    if c_vcpkg_includes(host,os.get_env("VCPKG_INSTALLED_DIR",context.temp_allocator),triplet) { return }
    for base in ([]string{p.inputs.catalog.root,join_path(p.inputs.catalog.root,"build")}) {
        if c_vcpkg_includes(host,join_path(base,"vcpkg_installed"),triplet) { return }
    }
    root:=os.get_env("VCPKG_ROOT",context.temp_allocator)
    if root=="" {
        if exe:=c_tool(p,"vcpkg"); exe!="" {
            if real,err:=os.get_absolute_path(exe,context.temp_allocator); err==nil { root=filepath.dir(real) }
        }
    }
    if os.is_absolute_path(root) { c_vcpkg_includes(host,join_path(root,"installed"),triplet) }
}

c_discover_host :: proc(inputs:^C_Inputs) {
    p:=c_probes(inputs)
    host:=&inputs.search.host
    c_compiler_includes(&p,host)
    when ODIN_OS==.Darwin {
        sdk:=os.get_env("SDKROOT",context.temp_allocator)
        if !os.is_absolute_path(sdk) || !os.is_directory(sdk) {
            sdk=strings.trim_space(c_probe(&p,"/usr/bin/xcrun",{"--sdk","macosx","--show-sdk-path"}))
        }
        c_apple_sdk(host,sdk)
    } else when ODIN_OS==.Windows {
        c_windows_includes(&p,host)
    }
    c_vcpkg(&p,host)
    when ODIN_OS!=.Windows {
        prefix:=strings.trim_space(c_probe(&p,c_tool(&p,"brew"),{"--prefix"}))
        if prefix=="" { prefix=os.get_env("HOMEBREW_PREFIX",context.temp_allocator) }
        c_brew_includes(inputs,host,prefix)
    }
    c_pkg_config(&p,host)
    for key in ([]string{"CPATH","C_INCLUDE_PATH","INCLUDE","CMAKE_PREFIX_PATH"}) {
        paths,_:=os.split_path_list(os.get_env(key,context.temp_allocator),context.temp_allocator)
        for path in paths { c_host_dir(host,c_environment_include(key,path),prefix=true) }
    }
    cfg:=&inputs.catalog.analysis_settings
    if cfg.odin_root!="" { c_include_tree(inputs,join_path(cfg.odin_root,"vendor"),true) }
    for root in cfg.library_roots { c_include_tree(inputs,root,true) }
    for collection in cfg.collections { c_include_tree(inputs,collection.path,true) }
}
