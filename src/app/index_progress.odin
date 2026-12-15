package main

import "core:fmt"
import e "../engine"
import ui "../ui"

// The row sits above the search box and doubles as the catalog summary when
// idle, so completion never moves a tree row out from under the pointer.
explorer_index_progress :: proc(a:^Editor,bounds:ui.Rect) -> bool {
    p:=e.job_index_progress(a.index_job)
    if p.stage==.Idle { return false }
    ctx:=&a.ui
    if p.stage==.Ready {
        // Start at the first rendered completion, including jobs that finished
        // between frames. A deferred syntax pass can finish on the same job.
        if a.index_completion_until==0 || a.index_completion_was_syntax!=p.full_syntax_pass {
            a.index_completion_until=ctx.frame_time+1.0
            a.index_completion_was_syntax=p.full_syntax_pass
        }
        if ctx.frame_time>=a.index_completion_until { return false }
    }
    draw_job_progress(ctx,bounds,index_progress_label(p),p.completed,p.total,p.stage==.Ready)
    return true
}

index_progress_label :: proc(p:e.Index_Progress) -> string {
    labels:=[e.Index_Stage]string{
        .Idle="", .Load_Cache="Loading index cache", .Discover="Finding source files",
        .Source_Files="Indexing files", .Imported_Files="Indexing imports", .Packages="Indexing packages",
        .Resolve="Preparing references", .References="Resolving references", .Restore="Restoring index",
        .C_Files="Indexing C files", .ASM_Files="Indexing assembly files", .LD_Files="Indexing linker scripts",
        .Save="Saving index", .Syntax="Loading syntax", .Ready="Index complete",
    }
    return "Syntax complete" if p.stage==.Ready && p.full_syntax_pass else labels[p.stage]
}

draw_job_progress :: proc(ctx:^ui.Context,bounds:ui.Rect,label:string,completed,total:int,complete:=false) {
    caption:=ui.Rect{bounds.x,bounds.y,bounds.w,bounds.h-5}
    track:=ui.Rect{bounds.x+ctx.style.padding,bounds.y+bounds.h-4,max(0,bounds.w-2*ctx.style.padding),4}
    fill:=track
    if !complete {
        if total>0 {
            done:=clamp(completed,0,total)
            count:=fmt.tprintf("%d/%d",done,total)
            w:=ctx.text_width(ctx.style.font,count)+2*ctx.style.padding
            ui.draw_control_text(ctx,count,{bounds.x+bounds.w-w,caption.y,w,caption.h},.SECONDARY_TEXT)
            caption.w=max(0,caption.w-w)
            fill.w=i32(i64(track.w)*i64(done)/i64(total))
        } else {
            // Show activity when the current stage has no known denominator.
            fill.w=min(track.w,max(1,track.w/4))
            cycle:=int(ctx.frame_time*900)%1800
            fill.x+=(track.w-fill.w)*i32(min(cycle,1800-cycle))/900
        }
    }
    ui.draw_control_text(ctx,label,caption,.TEXT)
    ui.draw_rect(ctx,track,ctx.style.colors[.BORDER])
    ui.draw_rect(ctx,fill,ctx.style.colors[.ACCENT])
}
