package engine

import "core:sync"

Index_Stage :: enum { Idle, Load_Cache, Discover, Source_Files, Imported_Files, Packages, Resolve, References, Restore, C_Files, ASM_Files, LD_Files, Save, Syntax, Ready }
Index_Progress :: struct {
    stage: Index_Stage,
    completed,total: int, // Units belong to the current stage. Zero total means unknown.
    full_syntax_pass: bool,
}

// The UI can poll this before publication without touching the worker's catalog.
job_index_progress :: proc(j:^Job) -> Index_Progress {
    if j==nil || j.kind!=.Index { return {} }
    sync.mutex_lock(&j.mutex); defer sync.mutex_unlock(&j.mutex)
    if j.stop_requested { return {} }
    snapshot:=j.index_progress
    if j.finished {
        if j.exit_code!=0 || j.syntax.stale { return {} }
        snapshot.stage=.Ready
    }
    return snapshot
}

index_stage :: proc(j:^Job,stage:Index_Stage,total:=0) {
    if j==nil { return }
    sync.mutex_lock(&j.mutex); defer sync.mutex_unlock(&j.mutex)
    j.index_progress.stage=stage
    j.index_progress.completed=0
    j.index_progress.total=total
}

index_advance :: proc(j:^Job,count:=1) {
    if j==nil { return }
    sync.mutex_lock(&j.mutex); defer sync.mutex_unlock(&j.mutex)
    j.index_progress.completed+=count
}
