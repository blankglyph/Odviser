package engine

import "core:os"
import "core:path/filepath"
import "core:strings"
import win "core:sys/windows"

c_windows_kits_root :: proc() -> string {
    // Native and WOW64 registry views can differ on 64-bit systems.
    for view in ([]win.DWORD{0,0x00020000}) {
        buf:[1024]u16
        size:=win.DWORD(size_of(buf))
        status:=win.RegGetValueW(win.HKEY_LOCAL_MACHINE,win.L("SOFTWARE\\Microsoft\\Windows Kits\\Installed Roots"),
            win.L("KitsRoot10"),win.RRF_RT_REG_SZ | view,nil,&buf,&size)
        if status==0 && size>2 {
            path,_:=win.utf16_to_utf8_alloc(buf[:size/2-1])
            if os.is_absolute_path(path) { return path }
        }
    }
    return ""
}

c_windows_includes :: proc(p:^C_Probes,host:^C_Host_Includes) {
    env :: proc(key:string) -> string { return os.get_env(key,context.temp_allocator) }
    // Respect a Developer Prompt's selected toolset. Otherwise ask the
    // installer for the active installation, without executing any batch file.
    tools:=env("VCToolsInstallDir")
    if os.is_absolute_path(tools) {
        c_host_dir(host,join_path(tools,"include"))
    } else {
        vc:=env("VCINSTALLDIR")
        if !os.is_absolute_path(vc) {
            vs:=env("VSINSTALLDIR")
            if !os.is_absolute_path(vs) {
                exe:=c_tool(p,"vswhere")
                if exe=="" { exe=join_path(env("ProgramFiles(x86)"),"Microsoft Visual Studio","Installer","vswhere.exe") }
                vs=strings.trim_space(c_probe(p,exe,{"-latest","-products","*","-requires",
                    "Microsoft.VisualStudio.Component.VC.Tools.x86.x64","-property","installationPath","-utf8"}))
            }
            if os.is_absolute_path(vs) { vc=join_path(vs,"VC") }
        }
        c_msvc_headers(host,vc)
    }
    root:=env("WindowsSdkDir")
    if !os.is_absolute_path(root) { root=c_windows_kits_root() }
    if !os.is_absolute_path(root) { root=join_path(env("ProgramFiles(x86)"),"Windows Kits","10") }
    c_windows_sdk(host,root,env("WindowsSDKVersion"))
    if ucrt:=env("UniversalCRTSdkDir"); os.is_absolute_path(ucrt) {
        if version:=env("UCRTVersion"); version!="" {
            if _,valid:=c_sdk_version(version); valid { c_host_dir(host,join_path(ucrt,"Include",version,"ucrt")) }
        }
    }
    // MSYS2 exports a native prefix or a POSIX path such as /ucrt64.
    // Match that environment before falling back to the first bin on PATH.
    for key in ([]string{"MINGW_PREFIX","MSYSTEM_PREFIX"}) {
        if prefix:=env(key); os.is_absolute_path(prefix) && filepath.volume_name(prefix)!="" {
            c_host_dir(host,join_path(prefix,"include"),prefix=true)
            return
        }
    }
    active:=strings.to_lower(env("MSYSTEM"),context.temp_allocator)
    switch active {
    case "ucrt64","mingw64","mingw32","clang64","clangarm64","clang32":
        if base:=env("MSYS2_ROOT"); os.is_absolute_path(base) {
            c_host_dir(host,join_path(base,active,"include"),prefix=true)
            return
        }
    case: active=""
    }
    for path in p.paths {
        if !strings.equal_fold(filepath.base(path),"bin") { continue }
        prefix:=filepath.dir(path)
        if active!="" && !strings.equal_fold(filepath.base(prefix),active) { continue }
        switch strings.to_lower(filepath.base(prefix),context.temp_allocator) {
        case "ucrt64","mingw64","mingw32","clang64","clangarm64","clang32":
            c_host_dir(host,join_path(prefix,"include"),prefix=true)
            return
        }
    }
}
