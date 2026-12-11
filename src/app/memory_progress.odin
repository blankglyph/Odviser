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
        .Preparing_Map="Preparing the memory map…",
    }
    return labels[stage]
}

project_loading_progress :: proc(a:^Editor) -> (label:string,completed,total:int) {
    if job:=a.cleanup_review.pending; job!=nil && catalog_syntax_ready(a) {
        if sync.atomic_load(&job.stop) { return "Stopping memory analysis…",0,0 }
        if job.selecting_reset { return "Tracing reset references…",0,0 }
        p:=e.memory_progress_snapshot(&job.progress)
        return memory_progress_label(p.stage),p.completed,p.total
    }
    p:=e.job_index_progress(a.index_job)
    if p.stage!=.Idle && p.stage!=.Ready {
        return index_progress_label(p),p.completed,p.total
    }
    return "",0,0
}

memory_overview_progress :: proc(a:^Editor,rect:gfx.Rectangle) {
    sites:=current_memory_sites(a)
    ctx:=&a.ui
    if !panel(ctx,"Memory overview",rect) { return }; defer ui.end_window(ctx)
    row(ctx,34)
    bounds:=ui.layout_next(ctx)
    bounds.w=min(bounds.w,520)
    label,completed,total:=project_loading_progress(a)
    if label=="" { label="Waiting for the project index…" }
    draw_job_progress(ctx,bounds,label,completed,total)
    if sites!=nil { memory_sites_panel(a,sites) }
    else if job:=a.cleanup_review.pending; job!=nil && !job.verify_only && !sync.atomic_load(&job.stop) {
        row(ctx,24)
        ui.draw_control_text(ctx,"Allocation sites unavailable until verified. Warnings pending.",ui.layout_next(ctx),.ACCENT)
    }
}
