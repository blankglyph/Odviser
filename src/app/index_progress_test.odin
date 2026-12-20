package main

import "core:testing"
import e "../engine"
import ui "../ui"

@test
toolbar_reports_project_and_memory_work_without_an_open_overview :: proc(t:^testing.T) {
    a:=new(Editor); defer free(a)
    ctx:=&a.ui; ui.init(ctx,nil,nil); defer ui.destroy(ctx)
    ctx.text_width=proc(_:ui.Font,s:string)->i32 { return i32(len(s))*7 }
    ctx.text_height=proc(_:ui.Font)->i32 { return 16 }
    a.root="Current project"; a.explore_only=true
    index:=e.Job{kind=.Index,index_progress={stage=.Source_Files,completed=1,total=4}}
    a.index_job=&index
    for width in ([2]f32{1200,400}) {
        draw :: proc(a:^Editor,width:f32) { ui.begin(&a.ui); toolbar(a,width); ui.end(&a.ui) }
        index.finished=false; a.cleanup_review.pending=nil
        draw(a,width)
        testing.expect(t,map_test_text(a,"Indexing files") && map_test_text(a,"1/4"))
        index.finished=true; a.catalog=&index.catalog
        job:Cleanup_Review_Build; a.cleanup_review.pending=&job
        e.memory_progress_begin(&job.progress,.Allocations,4)
        e.memory_progress_advance(&job.progress); e.memory_progress_advance(&job.progress)
        draw(a,width)
        testing.expect(t,map_test_text(a,"Analyzing allocation lifetimes…") && map_test_text(a,"2/4"))
        track,fill:ui.Rect
        for cmd in ctx.commands {
            if r,ok:=cmd.variant.(ui.Command_Rect); ok && r.rect.h==4 {
                if r.color==ctx.style.colors[.BORDER] { track=r.rect }
                if r.color==ctx.style.colors[.ACCENT] { fill=r.rect }
            }
        }
        testing.expect(t,track.w>0 && fill.x==track.x && fill.w==track.w/2)
        a.cleanup_review.pending=nil
        draw(a,width)
        testing.expect(t,map_test_text(a,a.root) && !map_test_text(a,"2/4"))
    }
}

@(test)
source_explorer_paints_measured_and_indeterminate_progress :: proc(t:^testing.T) {
    a:=new(Editor); defer free(a)
    ctx:=&a.ui
    ui.init(ctx,nil,nil); defer ui.destroy(ctx)
    ctx.text_width=proc(_:ui.Font,s:string)->i32 { return i32(len(s))*7 }
    ctx.text_height=proc(_:ui.Font)->i32 { return 16 }
    job:=e.Job{kind=.Index,index_progress={stage=.Discover}}
    a.index_job=&job

    Frame :: struct { visible:bool, label,count:string, track,fill:ui.Rect }
    draw :: proc(a:^Editor,now:f64) -> (f:Frame) {
        ctx:=&a.ui
        ui.begin(ctx,now=now)
        ui.push_clip_rect(ctx,{0,0,300,80})
        f.visible=explorer_index_progress(a,{10,20,220,24})
        ui.pop_clip_rect(ctx)
        for cmd in ctx.commands {
            switch c in cmd.variant {
            case ui.Command_Rect:
                if c.color==ctx.style.colors[.BORDER] { f.track=c.rect }
                if c.color==ctx.style.colors[.ACCENT] { f.fill=c.rect }
            case ui.Command_Text:
                if c.color==ctx.style.colors[.TEXT] { f.label=c.str }
                if c.color==ctx.style.colors[.SECONDARY_TEXT] { f.count=c.str }
            case ui.Command_Icon:
            case ui.Command_Wire,ui.Command_Triangle,ui.Command_Image:
            }
        }
        ui.end(ctx)
        return
    }
    // Text belongs to the frame arena and expires at the next ui.begin.
    first:=draw(a,1)
    testing.expect(t,first.visible && first.label=="Finding source files" && first.count=="" && first.fill.w>0)
    next:=draw(a,1.5)
    testing.expect(t,first.fill.x!=next.fill.x)
    // Publishing the tree does not finish the index.
    job.preview_ready=true; a.catalog=&job.catalog
    job.index_progress={stage=.References,completed=96,total=256}
    measured:=draw(a,2)
    testing.expect(t,measured.visible && measured.label=="Resolving references" && measured.count=="96/256")
    testing.expect(t,measured.track.w>0 && measured.fill.w==measured.track.w*96/256 && measured.fill.x==measured.track.x)
    job.index_progress={stage=.Save}
    testing.expect_value(t,draw(a,3).label,"Saving index")
    job.finished=true
    done:=draw(a,6)
    testing.expect(t,done.visible && done.label=="Index complete" && done.fill==done.track)
    testing.expect(t,!draw(a,7.1).visible,"return to the catalog summary after completion")
    // A later syntax pass can start and finish entirely between frames.
    job.index_progress={stage=.Syntax,completed=3,total=3,full_syntax_pass=true}
    testing.expect_value(t,draw(a,9).label,"Syntax complete")
    testing.expect(t,!draw(a,10.1).visible)
    job.stop_requested=true
    testing.expect(t,!draw(a,11).visible)
    job=e.Job{kind=.Scan}
    testing.expect(t,!draw(a,12).visible,"checking for edits is separate from indexing")
}

@(test)
memory_overview_paints_indexing_and_analysis_progress :: proc(t:^testing.T) {
    a:=new(Editor); defer free(a)
    ctx:=&a.ui
    ui.init(ctx,nil,nil); defer ui.destroy(ctx)
    ctx.text_width=proc(_:ui.Font,s:string)->i32 { return i32(len(s))*7 }
    ctx.text_height=proc(_:ui.Font)->i32 { return 16 }

    Frame :: struct { label,count:string, track,fill:ui.Rect }
    draw :: proc(a:^Editor,now:f64) -> (f:Frame) {
        ctx:=&a.ui
        ui.begin(ctx,now=now)
        memory_overview_progress(a,{0,0,800,300})
        for cmd in ctx.commands {
            #partial switch c in cmd.variant {
            case ui.Command_Rect:
                if c.color==ctx.style.colors[.BORDER] { f.track=c.rect }
                if c.color==ctx.style.colors[.ACCENT] { f.fill=c.rect }
            case ui.Command_Text:
                if c.color==ctx.style.colors[.TEXT] { f.label=c.str }
                if c.color==ctx.style.colors[.SECONDARY_TEXT] { f.count=c.str }
            }
        }
        ui.end(ctx)
        return
    }

    index:=e.Job{kind=.Index,index_progress={stage=.Source_Files,completed=3,total=12}}
    a.index_job=&index
    indexing:=draw(a,1)
    testing.expect(t,indexing.label=="Indexing files" && indexing.count=="3/12" && indexing.fill.w==indexing.track.w/4)
    a.catalog=&index.catalog; a.catalog.syntax_pending=true
    index.index_progress={stage=.Syntax,completed=8,total=12,full_syntax_pass=true}
    testing.expect_value(t,draw(a,2).label,"Loading syntax")

    a.catalog.syntax_pending=false
    job:Cleanup_Review_Build
    a.cleanup_review.pending=&job
    e.memory_progress_begin(&job.progress,.Procedures,total=4)
    e.memory_progress_advance(&job.progress)
    procedures:=draw(a,3)
    testing.expect(t,procedures.label=="Indexing memory operations by procedure…" && procedures.count=="1/4")
    testing.expect(t,procedures.fill.w>0 && procedures.fill.w==procedures.track.w/4)
    e.memory_progress_begin(&job.progress,.Allocations,total=4)
    e.memory_progress_advance(&job.progress); e.memory_progress_advance(&job.progress)
    allocations:=draw(a,4)
    testing.expect(t,allocations.label=="Analyzing allocation lifetimes…" && allocations.count=="2/4")
    testing.expect(t,allocations.fill.w>procedures.fill.w && allocations.fill.w==allocations.track.w/2)

    e.memory_progress_begin(&job.progress,.Hazards)
    busy:=draw(a,5)
    testing.expect(t,busy.label=="Checking ownership and lifetime hazards…" && busy.count=="")
    later:=draw(a,5.5)
    testing.expect(t,busy.fill.w>0 && busy.fill.w<busy.track.w && busy.fill.x!=later.fill.x)
}
