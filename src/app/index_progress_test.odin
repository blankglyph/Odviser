package main

import "core:testing"
import e "../engine"
import ui "../ui"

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
            case ui.Command_Wire:
            }
        }
        ui.end(ctx)
        return
    }
    first:=draw(a,1); next:=draw(a,1.5)
    testing.expect(t,first.visible && first.label=="Finding source files" && first.count=="" && first.fill.w>0 && first.fill.x!=next.fill.x)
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
