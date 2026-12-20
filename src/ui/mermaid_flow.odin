package ui

import "core:strings"

Flow_Node :: struct {
    name:string,
    shape:enum { Box, Round, Decision, Waypoint },
    rank, incoming:int,
    label:Mermaid_Text,
    w,h,slot:i32,
    center:Vec2,
}
Flow_Edge :: struct {
    from,to:int,
    caption:string,
    label:Mermaid_Text,
    arrow:bool,
}
Flow_Graph :: struct {
    ids:map[string]int,
    nodes:[dynamic]Flow_Node,
    edges:[dynamic]Flow_Edge,
}

flow_node :: proc(g:^Flow_Graph,input:^string) -> int {
    s:=strings.trim_space(input^)
    i:=0
    for i<len(s) && (markdown_word_byte(s[i]) || s[i]=='_' || s[i]=='-' && !strings.has_prefix(s[i:],"--")) { i+=1 }
    if i==0 { return -1 }
    id:=s[:i]
    idx,exists:=g.ids[id]
    if !exists {
        idx=len(g.nodes)
        if idx>=128 { return -1 }
        g.ids[id]=idx
        append(&g.nodes,Flow_Node{name=id})
    }
    s=strings.trim_space(s[i:])
    if s!="" && (s[0]=='[' || s[0]=='(' || s[0]=='{') {
        close:=u8(']')
        node:=&g.nodes[idx]
        node.shape=.Box
        if s[0]=='(' { close=')'; node.shape=.Round }
        if s[0]=='{' { close='}'; node.shape=.Decision }
        quoted:=false
        end:=1
        for end<len(s) {
            if s[end]=='"' { quoted=!quoted }
            if !quoted && s[end]==close { break }
            end+=1
        }
        if end>=len(s) { return -1 }
        node.name=mermaid_unquote(s[1:end])
        if node.name=="" { return -1 }
        s=strings.trim_space(s[end+1:])
    }
    input^=s
    return idx
}

flow_parse :: proc(g:^Flow_Graph,lines:[]string) -> bool {
    g.ids=make(map[string]int)
    for line in lines {
        s:=line
        from:=flow_node(g,&s)
        if from<0 { return false }
        for s!="" {
            arrow:=strings.has_prefix(s,"-->")
            if !arrow && !strings.has_prefix(s,"---") { return false }
            s=strings.trim_space(s[3:])
            caption:=""
            if strings.has_prefix(s,"|") {
                end:=strings.index_byte(s[1:],'|')
                if end<0 { return false }
                caption=mermaid_unquote(s[1:end+1])
                s=s[end+2:]
            }
            to:=flow_node(g,&s)
            if to<0 || len(g.edges)>=256 { return false }
            append(&g.edges,Flow_Edge{from=from,to=to,caption=caption,arrow=arrow})
            g.nodes[to].incoming+=1
            from=to
        }
    }
    return len(g.nodes)>0
}

// Longest path layering. Route edges that skip ranks through empty slots so
// they can't run through the intervening boxes. Leave cycles as source.
flow_rank :: proc(g:^Flow_Graph) -> int {
    // A shared arrow into a join needs distinct slots for incoming labels.
    count:=len(g.edges)
    for i in 0..<count {
        edge:=g.edges[i]
        if edge.caption=="" || g.nodes[edge.to].incoming<2 { continue }
        via:=len(g.nodes)
        append(&g.nodes,Flow_Node{shape=.Waypoint,incoming=1})
        append(&g.edges,Flow_Edge{from=edge.from,to=via,caption=edge.caption})
        g.edges[i].from=via
        g.edges[i].caption=""
    }
    ready:=make([dynamic]int)
    for node,i in g.nodes { if node.incoming==0 { append(&ready,i) } }
    ranks:=1
    for head:=0; head<len(ready); head+=1 {
        idx:=ready[head]
        for edge in g.edges {
            if edge.from!=idx { continue }
            node:=&g.nodes[edge.to]
            node.rank=max(node.rank,g.nodes[idx].rank+1)
            ranks=max(ranks,node.rank+1)
            node.incoming-=1
            if node.incoming==0 { append(&ready,edge.to) }
        }
    }
    if len(ready)!=len(g.nodes) { return 0 }
    original:=len(g.edges)
    for i in 0..<original {
        edge:=g.edges[i]
        for rank:=g.nodes[edge.from].rank+1; rank<g.nodes[edge.to].rank; rank+=1 {
            if len(g.nodes)>=384 { return 0 }
            via:=len(g.nodes)
            append(&g.nodes,Flow_Node{shape=.Waypoint,rank=rank})
            append(&g.edges,Flow_Edge{from=edge.from,to=via,caption=edge.caption})
            edge.from=via; edge.caption=""
        }
        g.edges[i]=edge
    }
    return ranks
}

flow_box :: proc(c:^Context,cache:^Markdown_Layout,n:Flow_Node) {
    if n.shape==.Waypoint { return }
    w,h:=n.w/2,n.h/2
    if n.shape==.Decision {
        for inset in 0..=1 {
            color:=MERMAID_COLORS[2] if inset==0 else c.style.colors[.TITLE_BG]
            top:=n.center-Vec2{0,h-i32(inset)*2}
            bottom:=n.center+Vec2{0,h-i32(inset)*2}
            side:=Vec2{w-i32(inset)*4,0}
            mermaid_triangle(cache,top,bottom,n.center-side,color)
            mermaid_triangle(cache,top,bottom,n.center+side,color)
        }
    } else {
        corner:=h if n.shape==.Round else i32(6)
        r:=Rect{n.center.x-w,n.center.y-h,2*w,2*h}
        markdown_box(cache,r,c.style.colors[.ACCENT],corner)
        markdown_box(cache,{r.x+1,r.y+1,r.w-2,r.h-2},c.style.colors[.BASE_FOCUS],corner-1)
    }
    mermaid_caption(c,cache,n.label,n.center,c.style.colors[.TITLE_TEXT])
}

mermaid_flow :: proc(c:^Context,cache:^Markdown_Layout,dir:string,lines:[]string,x,y,width:i32) -> i32 {
    horizontal:=dir=="LR" || dir=="RL"
    if !horizontal && dir!="TD" && dir!="TB" && dir!="BT" { return 0 }
    reverse:=dir=="BT" || dir=="RL"
    g:Flow_Graph
    if !flow_parse(&g,lines) { return 0 }
    ranks:=flow_rank(&g)
    if ranks==0 { return 0 }
    // The primary axis follows the arrows. Slots along the other axis
    // reserve room for both a node and its incoming edge caption.
    Layer :: struct { count,span,depth,gap,offset,cursor:i32 }
    layers:=make([]Layer,ranks)
    for n in g.nodes { layers[n.rank].count+=1 }
    for &n in g.nodes {
        layer:=&layers[n.rank]
        if n.shape==.Waypoint { n.slot=12; continue }
        limit:=clamp((width-8)/layer.count-36,112,300)
        if horizontal { limit=clamp(width/i32(ranks)-54,96,210) }
        if n.shape==.Decision { limit=clamp(limit*2/3,96,168) }
        n.label=mermaid_text(c,cache,n.name,limit)
        n.w=max(72,n.label.w+24)
        n.h=n.label.h+16
        if n.shape==.Decision {
            n.w=2*n.label.w+36
            n.h=2*n.label.h+16
        }
        n.slot=n.h if horizontal else n.w
        layer.depth=max(layer.depth,n.w if horizontal else n.h)
    }
    for &e in g.edges {
        n:=&g.nodes[e.to]
        layer:=&layers[n.rank]
        limit:=108 if horizontal else clamp(width/layer.count-30,110,220)
        e.label=mermaid_text(c,cache,e.caption,limit)
        n.slot=max(n.slot,(e.label.h if horizontal else e.label.w)+8)
        layer.gap=max(layer.gap,32+(e.label.w if horizontal else e.label.h))
    }
    for n in g.nodes { layers[n.rank].span+=n.slot+16 }
    length,breadth:=i32(0),i32(0)
    for &layer in layers {
        layer.offset=length+layer.gap
        length=layer.offset+layer.depth
        breadth=max(breadth,layer.span)
    }
    w,h:=breadth,length
    if horizontal { w,h=length,breadth }
    origin:=Vec2{x+max(4,(width-w)/2),y+12}
    cache.extent.x=max(cache.extent.x,origin.x+w+4)
    axis:=Vec2{1,0} if horizontal else Vec2{0,1}
    cross:=Vec2{axis.y,axis.x}
    if reverse { origin+=axis*length; axis= -axis }
    for &n in g.nodes {
        layer:=&layers[n.rank]
        side:=(breadth-layer.span)/2+layer.cursor+(n.slot+16)/2
        n.center=origin+axis*(layer.offset+layer.depth/2)+cross*side
        layer.cursor+=n.slot+16
    }
    line:=c.style.colors[.SECONDARY_TEXT]
    for e in g.edges {
        a,b:=g.nodes[e.from],g.nodes[e.to]
        start:=a.center+axis*((a.w if horizontal else a.h)/2)
        tip:=b.center-axis*((b.w if horizontal else b.h)/2)
        layer:=layers[b.rank]
        bend:=layer.offset-layer.gap+10
        turn:=origin+axis*bend
        left,right:=turn,turn
        if horizontal { left.y=start.y; right.y=tip.y }
        else { left.x=start.x; right.x=tip.x }
        mermaid_segment(cache,start,left,line)
        mermaid_segment(cache,left,right,line)
        if e.caption!="" {
            size:=e.label.w if horizontal else e.label.h
            center:=right+axis*(6+size/2)
            mermaid_caption(c,cache,e.label,center,c.style.colors[.ACCENT])
            right+=axis*(10+size)
        }
        mermaid_segment(cache,right,tip-axis*6 if e.arrow else tip,line)
        if e.arrow { mermaid_arrow(cache,tip,axis,line) }
    }
    for n in g.nodes { flow_box(c,cache,n) }
    return h+24
}
