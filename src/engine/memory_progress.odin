package engine

import "core:sync"

Memory_Stage :: enum {
    Checking, Loading, Indexing, Procedures, Linking,
    Preparing_Analysis, Allocators, Resolving_Releases, Allocations, Hazards, Summarizing, Saving, Preparing_Map,
}

Memory_Progress_Snapshot :: struct {
    stage:Memory_Stage,
    completed,total:int, // Counts apply to the current stage; zero total means unknown.
}

Memory_Progress :: struct {
    mutex:sync.Mutex,
    snapshot:Memory_Progress_Snapshot,
}

memory_progress_snapshot :: proc(progress:^Memory_Progress) -> Memory_Progress_Snapshot {
    sync.mutex_lock(&progress.mutex); defer sync.mutex_unlock(&progress.mutex)
    return progress.snapshot
}

memory_progress_begin :: proc(progress:^Memory_Progress,stage:Memory_Stage,total:=0) {
    if progress==nil { return }
    sync.mutex_lock(&progress.mutex); defer sync.mutex_unlock(&progress.mutex)
    progress.snapshot={stage=stage,total=total}
}

memory_progress_advance :: proc(progress:^Memory_Progress) {
    if progress==nil { return }
    sync.mutex_lock(&progress.mutex); defer sync.mutex_unlock(&progress.mutex)
    progress.snapshot.completed+=1
}
