package main

import "core:sync"
import e "../engine"
import gfx "../desktop"
import ui "../ui"

memory_progress_label :: proc(stage:e.Memory_Stage) -> string {
    labels:=[e.Memory_Stage]string{
        .Checking="Checking project sources…", .Loading="Loading the saved Memory overview…",
        .Indexing="Preparing the memory index…", .Procedures="Indexing memory operations by procedure…",
        .Linking="Linking calls and storage…", .Preparing_Analysis="Preparing allocation analysis…",
        .Allocators="Tracing allocators…", .Resolving_Releases="Resolving releases…",
        .Allocations="Analyzing allocation lifetimes…", .Hazards="Checking ownership and lifetime hazards…",
        .Summarizing="Preparing Memory overview results…", .Saving="Saving the Memory overview…",
    }
    return labels[stage]
}

memory_overview_progress :: proc(a:^Editor,rect:gfx.Rectangle) {
    ctx:=&a.ui
    if !panel(ctx,"Memory overview",rect) { return }; defer ui.end_window(ctx)
    row(ctx,34)
    bounds:=ui.layout_next(ctx)
    bounds.w=min(bounds.w,520)
    if job:=a.cleanup_review.pending; job!=nil && catalog_syntax_ready(a) {
        if sync.atomic_load(&job.stop) {
            draw_job_progress(ctx,bounds,"Restarting memory analysis…",0,0)
        } else {
            p:=e.memory_progress_snapshot(&job.progress)
            draw_job_progress(ctx,bounds,memory_progress_label(p.stage),p.completed,p.total)
        }
        return
    }
    p:=e.job_index_progress(a.index_job)
    if p.stage!=.Idle && p.stage!=.Ready {
        draw_job_progress(ctx,bounds,index_progress_label(p),p.completed,p.total)
        return
    }
    ui.label(ctx,"Waiting for the project index…")
}
