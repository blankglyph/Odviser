package main

import "core:os"
import "core:strings"
import "core:sync"
import e "../engine"

memory_preload_path :: proc(settings_root:string) -> string {
    return e.join_path(settings_root,"memory-preload.txt")
}

load_memory_preload_disabled :: proc(settings_root:string) -> bool {
    if settings_root=="" { return false }
    path:=memory_preload_path(settings_root)
    if e.validate_plain_path(path)!="" { return false }
    data,err:=os.read_entire_file(path,context.temp_allocator)
    return err==nil && strings.trim_space(string(data))=="off"
}

set_memory_preload :: proc(a:^Editor,enabled:bool) {
    if enabled==!a.memory_preload_disabled { return }
    if a.settings_root!="" && !startup_run_is_automated(a) {
        path:=memory_preload_path(a.settings_root)
        err:=e.validate_plain_path(path)
        if err=="" {
            value:="on\n" if enabled else "off\n"
            err=e.write_metadata_file(path,transmute([]u8)value)
        }
        if err!="" { set_status(a,"Could not save the background memory setting: %s",err); return }
    }
    a.memory_preload_disabled=!enabled
    if !enabled { release_unused_memory_review(a) }
}

release_unused_memory_review :: proc(a:^Editor) {
    v:=&a.cleanup_review
    if v.pending==nil && !v.ready { return }
    if v.tracking.overlay!=nil || v.tracking.waiting_for_syntax || source_memory_active(a) || a.memory_view.enabled && memory_available(a) { return }
    for tab in a.tabs.items {
        if tab.map_kind==.MemoryOverview || memory_path_current(a,tab.path) { return }
    }
    if a.memory_preload_disabled { dismiss_cleanup_review(v) }
    else { v.check_on_use=true }
}

// Run after the catalog and saved workspace have been installed for this frame.
service_memory_preload :: proc(a:^Editor) {
    v:=&a.cleanup_review
    reap_cleanup_review(v)
    if a.memory_preload_disabled {
        // Finish a request from a memory view even if the user switched tabs.
        job:=v.pending
        if job==nil || sync.atomic_load(&job.stop) { return }
        if job.catalog!=a.catalog || job.tests!=a.include_tests { dismiss_cleanup_review(v); return }
    }
    prepare_cleanup_review(a,preload=true)
}
