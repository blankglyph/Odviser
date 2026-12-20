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

@test
sequence_notes_keep_participants_and_following_messages :: proc(t:^testing.T) {
    c:Context; init(&c,nil,nil); defer destroy(&c)
    c.text_width,c.text_height=test_width,test_height
    doc:=markdown_parse(`~~~mermaid
sequenceDiagram
    participant FW as Firmware
    participant L as Loader
    participant K as Kernel
    participant I as Init
    participant S as Services
    FW->>L: Load
    L->>L: Check
    L->>K: Start
    Note over FW: Services off
    K->>K: Tables
    Note left of FW: Before
    Note right of S: After
    Note over L,K: Handoff<br/>complete
    I->>S: Launch
~~~
`)
    cache:Markdown_Layout
    defer markdown_layout_destroy(&cache)
    markdown_layout(&c,&cache,doc,{code=5},1000,1,context.allocator)
    labels:=make(map[string]Rect,context.temp_allocator)
    for p in cache.pieces {
        if p.text!="" { labels[p.text]=p.rect }
        testing.expect(t,p.font!=5)
    }
    for label in ([]string{"Services off","Handoff","complete","Before","After","Tables","Launch"}) {
        testing.expect(t,label in labels,label)
    }
    testing.expect(t,labels["Start"].y<labels["Services off"].y && labels["Services off"].y<labels["Tables"].y)
    testing.expect(t,labels["Before"].x<labels["Firmware"].x && labels["After"].x>labels["Services"].x)
    testing.expect(t,labels["Loader"].x<labels["Handoff"].x && labels["Handoff"].x<labels["Kernel"].x)
    testing.expect(t,labels["Handoff"].y<labels["complete"].y && labels["complete"].y<labels["Launch"].y)
}

@test
markdown_async_figure_completion_matches_fresh_layout_without_measuring :: proc(t:^testing.T) {
    c:Context; init(&c,nil,nil); defer destroy(&c)
    c.text_width,c.text_height=test_width,test_height
    doc:=markdown_parse(`# Title
~~~mermaid
classDiagram
Animal <|-- Duck
~~~
Text
~~~mermaid
flowchart TD
A --> B
~~~
~~~
stateDiagram-v2
[*] --> Ready
~~~
# End`)
    slots:[3]Markdown_Figure
    cache:=Markdown_Layout{figures=slots[:]}
    defer markdown_layout_destroy(&cache)
    markdown_layout(&c,&cache,doc,{code=5},640,1,context.allocator)
    if !testing.expect(t,slots[0].start>0 && slots[1].start==0 && slots[2].start>0) { return }
    c.text_width=nil
    markdown_figure_ready(&cache,2,{180,68})
    markdown_figure_ready(&cache,0,{1100,300})
    markdown_layout(&c,&cache,doc,{code=5},640,1,context.allocator)
    c.text_width=test_width
    other:=Markdown_Layout{figures=slots[:]}
    defer markdown_layout_destroy(&other)
    markdown_layout(&c,&other,doc,{code=5},640,1,context.allocator)
    testing.expect_value(t,cache.extent,other.extent)
    testing.expect_value(t,len(cache.pieces),len(other.pieces))
    for line,i in cache.line_y { testing.expect_value(t,line,other.line_y[i]) }
    for p,i in cache.pieces { testing.expect_value(t,p,other.pieces[i]) }
    for pts,i in cache.triangles { testing.expect_value(t,pts,other.triangles[i]) }
    // A rejected preview must go back to literal source on the next layout.
    slots[0].failed=true; cache.dirty=true
    markdown_layout(&c,&cache,doc,{code=5},640,1,context.allocator)
    found:=false
    for p in cache.pieces { if p.font==5 && p.text=="classDiagram" { found=true } }
    testing.expect(t,found)
    testing.expect(t,!mermaid_candidate("",{"package main","main :: proc() {}"}))
    testing.expect(t,!mermaid_candidate("mermaid",{strings.repeat("X",65537,context.temp_allocator)}))
}
