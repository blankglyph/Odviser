package main

import "core:strings"
import gfx "../desktop"
import ui "../ui"

EXTENDED_MERMAID :: #config(ODVISER_MERMAID,false)

when EXTENDED_MERMAID {
    when ODIN_OS==.Windows {
        foreign import diagrams {
            "../../build/mermaid/release/odviser_diagrams.lib",
            "system:ws2_32.lib", "system:userenv.lib", "system:bcrypt.lib", "system:ntdll.lib",
        }
    } else {
        foreign import diagrams {"../../build/mermaid/release/libodviser_diagrams.a","system:gcc_s"}
    }

    Diagram_Raster :: struct {
        pixels:rawptr,
        width,height,pixel_width,pixel_height:i32,
    }
    foreign diagrams {
        odviser_diagram_submit :: proc "c" (data:rawptr,len:uint,out:^rawptr) -> i32 ---
        odviser_diagram_poll :: proc "c" (job:rawptr,out:^Diagram_Raster) -> i32 ---
        odviser_diagram_release :: proc "c" (job:rawptr) ---
    }

    // A slot is either a ticket or an uploaded image. References are weak:
    // the buffer releases its slots before freeing its arena. Retain the
    // measured size across evictions so scrolling never shrinks the page.
    Diagram_Slot :: struct {
        figure:^ui.Markdown_Figure,
        frame,bytes:int,
    }
    diagram_slots:[32]Diagram_Slot
    diagram_bytes,diagram_jobs:int
    DIAGRAM_BUDGET :: 64*1024*1024

    release_diagram :: proc(slot:^Diagram_Slot) {
        f:=slot.figure
        if f==nil { return }
        if f.job!=nil {
            odviser_diagram_release(f.job)
            f.job=nil
            diagram_jobs-=1
        }
        gfx.retire_diagram(f.texture)
        f.texture=nil
        diagram_bytes-=slot.bytes
        slot^={}
    }

    release_document_diagrams :: proc(layout:^ui.Markdown_Layout) {
        for &f in layout.figures {
            if f.job==nil && f.texture==nil { continue }
            for &slot in diagram_slots {
                if slot.figure==&f { release_diagram(&slot); break }
            }
        }
    }

    // Never reclaim a texture already referenced by this frame's commands.
    diagram_victim :: proc(frame:int,empty_ok:bool) -> ^Diagram_Slot {
        oldest:^Diagram_Slot
        for &slot in diagram_slots {
            if slot.figure==nil {
                if empty_ok { return &slot }
                continue
            }
            if slot.frame>=frame-1 { continue }
            if oldest==nil || slot.frame<oldest.frame { oldest=&slot }
        }
        return oldest
    }

    service_diagrams :: proc(ctx:^ui.Context,layout:^ui.Markdown_Layout,doc:ui.Markdown_Document,viewport:^ui.Container) {
        if viewport==nil || len(layout.figures)==0 || len(layout.line_y)==0 { return }
        top:=viewport.scroll.y
        bottom:=top+viewport.body.h
        // Locate visible fences without walking a long document on every frame.
        lo,hi:=0,len(doc.fences)
        for lo<hi {
            mid:=(lo+hi)/2
            end:=doc.fences[mid].end
            if end<len(layout.line_y) && layout.line_y[end]<=top { lo=mid+1 } else { hi=mid }
        }
        for i:=lo; i<len(doc.fences); i+=1 {
            if layout.line_y[doc.fences[i].start-1]>=bottom { break }
            f:=&layout.figures[i]
            if f.start==0 || f.failed { continue }
            if f.job==nil && f.texture==nil {
                if diagram_jobs>=4 { continue }
                slot:=diagram_victim(ctx.frame,true)
                if slot==nil { continue }
                release_diagram(slot)
                source:=strings.join(doc.lines[f.start:f.end],"\n",context.temp_allocator)
                status:=odviser_diagram_submit(raw_data(source),uint(len(source)),&f.job)
                if status<0 { f.failed=true; layout.dirty=true }
                if status<=0 { continue }
                slot^={figure=f,frame=ctx.frame}
                diagram_jobs+=1
                continue
            }
            for &slot in diagram_slots {
                if slot.figure!=f { continue }
                slot.frame=ctx.frame
                if f.job==nil { break }
                image:Diagram_Raster
                status:=odviser_diagram_poll(f.job,&image)
                if status==0 { break }
                bytes:=4*int(image.pixel_width)*int(image.pixel_height)
                for diagram_bytes+bytes>DIAGRAM_BUDGET {
                    victim:=diagram_victim(ctx.frame,false)
                    if victim==nil { break }
                    release_diagram(victim)
                }
                if status>0 && diagram_bytes+bytes<=DIAGRAM_BUDGET {
                    f.texture=gfx.diagram_texture(image.pixels,image.pixel_width,image.pixel_height)
                }
                odviser_diagram_release(f.job)
                f.job=nil
                diagram_jobs-=1
                if f.texture==nil {
                    f.failed=true
                    layout.dirty=true
                    slot={}
                } else {
                    slot.bytes=bytes
                    diagram_bytes+=bytes
                    ui.markdown_figure_ready(layout,i,{image.width,image.height})
                }
                break
            }
        }
    }

    cancel_hidden_diagrams :: proc(frame:int) {
        if diagram_jobs==0 { return }
        for &slot in diagram_slots {
            if slot.figure!=nil && slot.figure.job!=nil && slot.frame<frame { release_diagram(&slot) }
        }
    }
}
