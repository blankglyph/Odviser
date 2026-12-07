package engine

// Notifications only indicate that content may have changed. The editor
// confirms with a background scan before discarding a published snapshot.
// Linux registers individual directories during discovery. Uncovered paths
// and platforms without notifications require a scan at handoff.
begin_source_guard :: proc(g:^Source_Guard,root:string,config:^Config,scope:^Source_Guard=nil) {
    when ODIN_OS==.Windows {
        watch_root(g,root)
        for path in config.library_roots { watch_root(g,path) }
        for path in config.loaded_packages { watch_root(g,path) }
        for c in config.collections { watch_root(g,c.path) }
        watch_root(g,config.odin_root)
        if scope!=nil { scope.scope=true; watch_root(scope,metadata_dir(root)) }
    } else {
        if scope!=nil { guard_directory(scope,metadata_dir(root)) }
    }
}

when ODIN_OS!=.Windows && ODIN_OS!=.Linux {
    Source_Guard :: struct { incomplete:bool }
    guard_directory :: proc(g:^Source_Guard,path:string,project_root:=false) { if g!=nil { g.incomplete=true } }
    guard_changed :: proc(g:^Source_Guard) -> bool { return false }
    destroy_source_guard :: proc(g:^Source_Guard) {}
}
