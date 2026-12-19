package ui

import "core:strings"
import "core:testing"

@test
markdown_flowchart_renders_quoted_branches_and_reuses_layout :: proc(t:^testing.T) {
    c:Context; init(&c,nil,nil); defer destroy(&c)
    c.text_width,c.text_height=test_width,test_height
    doc:=markdown_parse(`~~~mermaid
flowchart TD
    E["Enter<br/>interrupt"] --> Q{"Which vector?"}
    Q -->|"32: timer"| T["Timer"]
    Q -->|"128: system call"| S["Run the call"]
    T --> D["Dispatch"]
    S --> D
~~~
After`)
    cache:Markdown_Layout
    defer markdown_layout_destroy(&cache)
    fonts:=Markdown_Fonts{code=5}
    markdown_layout(&c,&cache,doc,fonts,850,1,context.allocator)
    labels:=make(map[string]Rect,context.temp_allocator)
    for p in cache.pieces {
        if p.text!="" { labels[p.text]=p.rect }
        testing.expect(t,p.font!=fonts.code)
    }
    for s in ([]string{"Enter","interrupt","Which vector?","32: timer","128: system call","Dispatch","After"}) {
        testing.expect(t,s in labels,s)
    }
    testing.expect(t,labels["Enter"].y<labels["interrupt"].y && labels["Timer"].x<labels["Run the call"].x)
    testing.expect(t,labels["After"].y>labels["Dispatch"].y && len(cache.triangles)>=9)
    for pos,i in cache.line_y { if i>0 { testing.expect(t,cache.line_y[i-1]<=pos) } }
    c.text_width=nil
    markdown_layout(&c,&cache,doc,fonts,850,1,context.allocator)
    begin(&c)
    _=begin_window(&c,"Reader",{0,0,900,620},{.NO_TITLE,.NO_SCROLL})
    _,_=markdown_draw(&c,&cache)
    finish_controls(&c)
    triangles:=0
    for cmd in c.commands { if _,ok:=cmd.variant.(Command_Triangle); ok { triangles+=1 } }
    testing.expect_value(t,triangles,len(cache.triangles))
    c.text_width=test_width
    markdown_layout(&c,&cache,doc,fonts,220,1,context.allocator)
    testing.expect(t,cache.extent.x>220 && len(cache.triangles)==triangles)
}

@test
markdown_diagram_types_and_invalid_fences :: proc(t:^testing.T) {
    c:Context; init(&c,nil,nil); defer destroy(&c)
    c.text_width,c.text_height=test_width,test_height
    cache:Markdown_Layout
    defer markdown_layout_destroy(&cache)
    for item in ([]struct{fence,label:string, rendered:bool}{
        {"~~~\ngraph LR\nA --> B --> C\nA -->|skip| C\n~~~","skip",true},
        {"~~~Mermaid\nsequenceDiagram\nparticipant A as Alice\nA->>B: Send\nalt OK\nB-->>A: Reply\nend\n~~~","Reply",true},
        {"~~~mermaid\npie showData title CPU\n\"Idle\" : 75\n\"Load\" : 25\n~~~","Idle",true},
        {"~~~mermaid\nxychart-beta\nx-axis [A,B]\ny-axis \"CPU\" 0 --> 10\nbar [2,8]\n~~~","8",true},
        {"~~~mermaid\nxychart\nline [0.4, -1, 0]\n~~~","0.4",true},
        {"~~~text\ngraph LR\nA --> B\n~~~","graph LR",false},
        {"~~~mermaid\nflowchart TD\nA --> B","flowchart TD",false},
        {"~~~mermaid\nflowchart TD\nA --> B\nB --> A\n~~~","flowchart TD",false},
        {"~~~mermaid\nflowchart TD\nA -->|bad\n~~~","A -->|bad",false},
        {"~~~mermaid\nsequenceDiagram\nA->>B: Good\nalt oops\n~~~","alt oops",false},
        {"~~~mermaid\npie\n\"Invalid\" : -2\n~~~","pie",false},
        {"~~~mermaid\nxychart-beta\nx-axis [A,B]\nbar [10]\n~~~","bar [10]",false},
        {"~~~mermaid\nclassDiagram\nAnimal <|-- Duck\n~~~","classDiagram",false},
        {strings.concatenate({"~~~mermaid\nflowchart TD\n",strings.repeat("A --> B\n",513,context.temp_allocator),"~~~"},context.temp_allocator),"flowchart TD",false},
    }) {
        markdown_layout(&c,&cache,markdown_parse(item.fence),{code=5},660,1,context.allocator)
        found:=false
        for p in cache.pieces { if p.text==item.label && (p.font!=5)==item.rendered { found=true } }
        testing.expect(t,found,item.label)
        if !item.rendered { testing.expect_value(t,len(cache.triangles),0) }
    }
}
