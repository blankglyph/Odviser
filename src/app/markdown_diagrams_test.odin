package main

import "core:testing"
import ui "../ui"

when ODIN_TEST && EXTENDED_MERMAID {
    @test
    diagram_work_is_limited_to_visible_fences_and_released_on_close :: proc(t:^testing.T) {
        doc:=ui.markdown_parse("~~~mermaid\nclassDiagram\nParent <|-- Child\n~~~\n~~~mermaid\nstateDiagram-v2\n[*] --> Ready\n~~~")
        slots:=[2]ui.Markdown_Figure{{start=1,end=3},{start=5,end=7}}
        layout:=ui.Markdown_Layout{figures=slots[:]}
        layout.line_y=make([dynamic]i32,8,allocator=context.temp_allocator)
        for &pos,i in layout.line_y { pos=i32(i*60) }
        ctx:=ui.Context{frame=20}
        viewport:=ui.Container{body={0,0,500,120}}
        service_diagrams(&ctx,&layout,doc,&viewport)
        testing.expect(t,slots[0].job!=nil && slots[1].job==nil)
        ctx.frame+=1
        viewport.scroll.y=240
        service_diagrams(&ctx,&layout,doc,&viewport)
        cancel_hidden_diagrams(ctx.frame)
        testing.expect(t,slots[0].job==nil && slots[1].job!=nil)
        release_document_diagrams(&layout)
        testing.expect(t,slots[1].job==nil && diagram_jobs==0)
    }
}
