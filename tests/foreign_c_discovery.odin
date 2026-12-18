package acceptance

import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import e "../src/engine"

@test
foreign_c_installed_search_precedes_fallback :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"foreign-c-priorities")
    install:=test_root(t,"foreign-c-install")
    compiler:=e.join_path(install,"compiler includes")
    sdk_dir:=e.join_path(install,"sdk")
    fallback:=e.join_path(install,"include")
    for dir in ([]string{compiler,sdk_dir,fallback}) {
        testing.expect(t,os.make_directory_all(dir)==nil)
        cache_test_write(t,dir,"odv_duplicate.h","")
    }
    cache_test_write(t,compiler,"odv_compiler.h","")
    cache_test_write(t,sdk_dir,"odv_sdk.h","")
    cache_test_write(t,fallback,"odv_compiler.h","")
    cache_test_write(t,fallback,"odv_sdk.h","")
    cache_test_write(t,fallback,"odv_other.h","")
    catalog:=e.Catalog{root=root}
    search:=e.C_Header_Search{ready=true}
    inputs:=e.C_Inputs{catalog=&catalog,search=&search}
    search.dirs[fallback]=true
    e.c_compiler_search(&search.host,e.cat(" ",fallback,"\n#include <...> search starts here:\r\n ",
        compiler,"\r\nEnd of search list.\r\n ",fallback,"\n"))
    cache_test_write(t,install,"package.pc",`prefix=${pcfiledir}
includedir=${prefix}/sdk
Cflags: -DNOT_AN_INCLUDE=1 -I${includedir} -Irelative -I${unknown} -Xclang -load plugin
`)
    cache_test_write(t,fallback,"package.pc","Cflags: -I${pcfiledir}\n")
    cache_test_write(t,install,"cyclic.pc","a=${b}\nb=${a}\nCflags: -I${b}\n")
    e.c_read_pc_paths(&inputs,&search.host,install,fallback)
    testing.expect(t,len(search.host.dirs)==2)
    testing.expect(t,e.same_path(e.c_find_header(&inputs,"odv_compiler.h").dir,compiler))
    testing.expect(t,e.same_path(e.c_find_header(&inputs,"odv_sdk.h").dir,sdk_dir))
    testing.expect(t,e.c_find_header(&inputs,"odv_duplicate.h").ambiguous)
    testing.expect(t,!search.fallback_ready)
    testing.expect(t,e.same_path(e.c_find_header(&inputs,"odv_other.h").dir,fallback))
    testing.expect(t,search.fallback_ready)
    // A refresh owns a fresh search. Existing lookups remain stable within it.
    cache_test_write(t,compiler,"odv_sdk.h","")
    testing.expect(t,e.same_path(e.c_find_header(&inputs,"odv_sdk.h").dir,sdk_dir))
}

@test
foreign_c_platform_sdks :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"foreign-c-sdks")
    for name in ([]string{
        "Kits/Include/10.0.99.0/um","Kits/Include/10.0.120.0/um","Kits/Include/10.0.120.0/shared",
        "VC/Auxiliary/Build","VC/Tools/MSVC/14.2/include","VC/Tools/MSVC/14.10/include",
        "vcpkg/x64-windows/include","vcpkg/arm64-windows/include",
        "macOS.sdk/usr/include","macOS.sdk/System/Library/Frameworks/Kit.framework/Headers",
        "brew/opt/formula/include",
    }) { testing.expect(t,os.make_directory_all(e.join_path(root,name))==nil) }
    cache_test_write(t,root,"VC/Auxiliary/Build/Microsoft.VCToolsVersion.default.txt","14.2\r\n")
    for name in ([]string{"Kits/Include/10.0.99.0/um","Kits/Include/10.0.120.0/um",
            "VC/Tools/MSVC/14.2/include","VC/Tools/MSVC/14.10/include","vcpkg/x64-windows/include","vcpkg/arm64-windows/include"}) {
        cache_test_write(t,root,e.join_path(name,"version.h"),"")
    }
    catalog:=e.Catalog{root=test_root(t,"foreign-c-app")}
    search:=e.C_Header_Search{ready=true}
    inputs:=e.C_Inputs{catalog=&catalog,search=&search}
    host:=&search.host
    kits:=e.join_path(root,"Kits")
    e.c_windows_sdk(host,kits,"")
    testing.expect(t,len(host.dirs)==2 && e.same_path(e.c_find_header(&inputs,"version.h").dir,e.join_path(kits,"Include/10.0.120.0/um")))
    host^={}
    e.c_windows_sdk(host,kits,"10.0.99.0\\")
    testing.expect(t,e.same_path(e.c_match_in_dirs(&inputs,host.dirs,"version.h").dir,e.join_path(kits,"Include/10.0.99.0/um")))
    host^={}
    e.c_msvc_headers(host,e.join_path(root,"VC"))
    testing.expect(t,e.same_path(e.c_match_in_dirs(&inputs,host.dirs,"version.h").dir,e.join_path(root,"VC/Tools/MSVC/14.2/include")))
    host^={}
    testing.expect(t,e.c_vcpkg_includes(host,e.join_path(root,"vcpkg"),"x64-windows"))
    testing.expect(t,e.same_path(e.c_match_in_dirs(&inputs,host.dirs,"version.h").dir,e.join_path(root,"vcpkg/x64-windows/include")))
    testing.expect(t,!e.c_vcpkg_includes(host,e.join_path(root,"vcpkg"),"../sdk"))
    cache_test_write(t,root,"macOS.sdk/System/Library/Frameworks/Kit.framework/Headers/foo.h","")
    cache_test_write(t,root,"brew/opt/formula/include/odv_brew.h","")
    e.c_apple_sdk(host,e.join_path(root,"macOS.sdk"))
    e.c_brew_includes(&inputs,host,e.join_path(root,"brew"))
    match:=e.c_find_header(&inputs,"Kit/foo.h")
    testing.expect(t,match.framework && e.same_path(match.dir,e.join_path(root,"macOS.sdk/System/Library/Frameworks")))
    testing.expect(t,e.same_path(e.c_find_header(&inputs,"odv_brew.h").dir,e.join_path(root,"brew/opt/formula/include")))
}

@test
foreign_c_probe_boundaries :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    root:=test_root(t,"foreign-c-untrusted")
    install:=test_root(t,"foreign-c-tools")
    catalog:=e.Catalog{root=root}
    inputs:=e.C_Inputs{catalog=&catalog}
    probes:=e.c_probes(&inputs)
    probes.paths=nil
    append(&probes.paths,".",root,install)
    filename:="cc.exe" if ODIN_OS==.Windows else "cc"
    cache_test_write(t,root,filename,"#!/bin/sh\necho project-tool\n")
    testing.expect(t,e.c_tool(&probes,"cc")=="")
    testing.expect(t,e.c_probe(&probes,e.join_path(root,filename),nil)=="")
    when ODIN_OS!=.Windows {
        if os.symlink(e.join_path(root,"cc"),e.join_path(install,"cc"))==nil {
            testing.expect(t,e.c_tool(&probes,"cc")=="")
        }
        cache_test_write(t,install,"clang","#!/bin/sh\necho compiler-output >&2\n")
        testing.expect(t,os.chmod(e.join_path(install,"clang"),transmute(os.Permissions)u32(0o755))==nil)
        tool:=e.c_tool(&probes,"clang")
        testing.expect(t,strings.trim_space(e.c_probe(&probes,tool,{"-v"},stderr=true))=="compiler-output")
        job:=e.Job{stop_requested=true}
        inputs.job=&job
        testing.expect(t,e.c_probe(&probes,tool,{"-v"},stderr=true)=="")
    }
}
