package acceptance

import "core:mem"
import "core:testing"
import e "../src/engine"

@(test)
file_active_matches_compiler :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)

    Case :: struct { target,path:string, active:bool }
    for c in ([]Case{
        {"windows_amd64","import_linux_helpers.odin",true},
        {"windows_amd64","thing_linux_test.odin",true},
        {"windows_amd64","linux.odin",true},
        {"windows_amd64","thing_windows_amd64.odin",true},
        {"windows_amd64","thing_amd64_windows.odin",true},
        {"windows_amd64","thing_linux.odin",false},
        {"windows_amd64","thing_wasm32.odin",false},
        {"windows_amd64","thing_i386.odin",false},
        {"windows_amd64","thing_riscv64.odin",false},
        {"windows_amd64","thing_linux_arm64.odin",false},
        {"windows_amd64","thing_arm64_windows.odin",false},
        {"windows_amd64","upper/thing_LINUX.odin",false},
        {"windows_amd64",".hidden.odin",false},
        {"windows_amd64","thing_linux.extra.odin",true},
        {"windows_amd64","thing_linux_amd64.odin",false},
        {"windows_amd64","thing_linux_windows.odin",true},
        {"windows_amd64","thing_arm64_amd64.odin",true},
        {"windows_amd64","thing_linux_.odin",true},
        // The compiler does not fold the Unicode long s to ASCII s.
        {"windows_amd64","thing_wa\u017fm32.odin",true},
        {"windows_amd64","thing_j\u017f_amd64.odin",true},
        {"freebsd_amd64","thing_freebsd.odin",true},
        {"freebsd_amd64","thing_windows.odin",false},
        {"freebsd_amd64","thing_windows_amd64.odin",false},
        {"js_wasm32","thing_js.odin",true},
        {"js_wasm32","thing_wasm32.odin",true},
        {"js_wasm32","thing_js_wasm32.odin",true},
        {"js_wasm32","thing_windows_amd64.odin",false},
        {"windows_i386","thing_i386.odin",true},
        {"windows_i386","thing_windows_amd64.odin",false},
        {"freestanding_amd64_sysv","thing_freestanding.odin",true},
        {"freestanding_amd64_sysv","thing_amd64.odin",true},
        {"","thing_windows_amd64.odin",ODIN_OS==.Windows && ODIN_ARCH==.amd64},
        {"freebsd","thing_freebsd_amd64.odin",ODIN_ARCH==.amd64},
        {"invalid_wasm32","thing_windows_wasm32.odin",ODIN_OS==.Windows},
        {"js_invalid","thing_js_amd64.odin",ODIN_ARCH==.amd64},
        {"windows_wa\u017fm32","thing_windows_amd64.odin",ODIN_ARCH==.amd64},
    }) {
        file,ok:=e.parse_catalog_source(c.path,"package sample\n")
        testing.expect(t,ok)
        config:=e.Config{target=c.target}
        testing.expectf(t,e.file_active(file,&config)==c.active,"%s on '%s' expected active=%v",c.path,c.target,c.active)
    }

    tagged,ok:=e.parse_catalog_source("tagged_wasm32.odin","#+build wasi\npackage sample\n")
    testing.expect(t,ok)
    config:=e.Config{target="js_wasm32"}
    testing.expect(t,!e.file_active(tagged,&config))
    config.target="wasi_wasm32"
    testing.expect(t,e.file_active(tagged,&config))
}
