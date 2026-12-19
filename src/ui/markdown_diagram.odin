package ui

import "core:math"
import "core:strconv"
import "core:strings"

// A bounded, local subset of Mermaid. Only layout misses reach this code.
// Parsers validate the whole fence before emitting pieces. Labels are slices
// of the immutable document, even after wrapping or splitting HTML breaks.
markdown_diagram :: proc(c:^Context,cache:^Markdown_Layout,lines:[]string,x,y,width:i32) -> i32 {
    if len(lines)<2 || len(lines)>512 { return 0 }
    context.allocator=context.temp_allocator
    input:=make([dynamic]string,0,len(lines))
    bytes:=0
    for raw in lines {
        bytes+=len(raw)
        if bytes>65536 { return 0 }
        s:=strings.trim_space(raw)
        if s=="" || strings.has_prefix(s,"%%") { continue }
        append(&input,strings.trim_space(strings.trim_suffix(s,";")))
    }
    if len(input)<2 { return 0 }
    header:=input[0]
    kind,_:=strings.fields_iterator(&header)
    args:=strings.trim_space(header)
    body:=input[1:]
    switch kind {
    case "graph","flowchart": return mermaid_flow(c,cache,args,body,x,y,width)
    case "sequenceDiagram": if args=="" { return mermaid_sequence(c,cache,body,x,y,width) }
    case "xychart","xychart-beta": if args=="" { return mermaid_xy(c,cache,body,x,y,width) }
    case "pie": return mermaid_pie(c,cache,args,body,x,y,width)
    }
    return 0
}

mermaid_triangle :: proc(cache:^Markdown_Layout,a,b,d:Vec2,color:Color) {
    x,y:=min(a.x,b.x,d.x),min(a.y,b.y,d.y)
    r:=Rect{x,y,max(a.x,b.x,d.x)-x,max(a.y,b.y,d.y)-y}
    if r.w==0 || r.h==0 { return }
    append(&cache.triangles,[3]Vec2{a,b,d})
    append(&cache.pieces,Markdown_Piece{rect=r,color=color,triangle=i32(len(cache.triangles))})
}

mermaid_segment :: proc(cache:^Markdown_Layout,a,b:Vec2,color:Color) {
    if a==b { return }
    markdown_box(cache,{min(a.x,b.x)-1,min(a.y,b.y)-1,abs(a.x-b.x)+2,abs(a.y-b.y)+2},color)
}

mermaid_arrow :: proc(cache:^Markdown_Layout,tip,dir:Vec2,color:Color) {
    base:=tip-dir*8
    half:=Vec2{-dir.y,dir.x}*5
    mermaid_triangle(cache,tip,base-half,base+half,color)
}

Mermaid_Text :: struct {
    lines:[]string,
    w,h:i32,
}

mermaid_text :: proc(c:^Context,cache:^Markdown_Layout,raw:string,limit:i32) -> (label:Mermaid_Text) {
    s:=raw
    rows:=make([dynamic]string)
    for s!="" {
        part:=s
        s=""
        if at:=strings.index(part,"<br"); at>=0 {
            for br in ([]string{"<br/>","<br>","<br />"}) {
                if strings.has_prefix(part[at:],br) {
                    s=part[at+len(br):]
                    part=part[:at]
                    break
                }
            }
        }
        for row in text_lines(c,part,limit,fit=cache.fonts.fit) {
            text:=strings.trim_space(part[row.start:row.end])
            append(&rows,text)
            label.w=max(label.w,c.text_width(c.style.font,text))
        }
    }
    label.lines=rows[:]
    label.h=i32(len(rows))*(c.text_height(c.style.font)+2)
    return
}

mermaid_caption :: proc(c:^Context,cache:^Markdown_Layout,label:Mermaid_Text,center:Vec2,color:Color) {
    y:=center.y-label.h/2
    for line in label.lines {
        x:=center.x-c.text_width(c.style.font,line)/2
        if line!="" { markdown_label(c,cache,c.style.font,line,{x,y},color) }
        y+=c.text_height(c.style.font)+2
    }
}

mermaid_unquote :: proc(raw:string) -> string {
    s:=strings.trim_space(raw)
    if len(s)>=2 && s[0]=='"' && s[len(s)-1]=='"' { return s[1:len(s)-1] }
    return s
}

MERMAID_COLORS :: [8]Color{
    {111,209,183,255},{115,177,239,255},{242,189,106,255},{186,151,235,255},
    {236,139,139,255},{135,206,226,255},{181,206,128,255},{232,159,207,255},
}

mermaid_pie :: proc(c:^Context,cache:^Markdown_Layout,args:string,body:[]string,x,y,available:i32) -> i32 {
    Slice :: struct { name,number:string, value:f64 }
    parts:=make([dynamic]Slice)
    title:=""
    total:f64
    w:i32
    lines,width:=body,available
    header:=strings.trim_space(strings.trim_prefix(args,"showData"))
    if header=="" && strings.has_prefix(lines[0],"title ") { header=lines[0]; lines=lines[1:] }
    if header!="" {
        if !strings.has_prefix(header,"title ") { return 0 }
        title=strings.trim_space(header[6:])
    }
    if len(lines)>len(MERMAID_COLORS) { return 0 }
    for line in lines {
        at:=strings.last_index_byte(line,':')
        if at<3 { return 0 }
        name:=strings.trim_space(line[:at])
        if len(name)<3 || name[0]!='"' || name[len(name)-1]!='"' { return 0 }
        name=mermaid_unquote(name)
        number:=strings.trim_space(line[at+1:])
        value,ok:=strconv.parse_f64(number)
        if !ok || !(value>=0 && value<=1e100) { return 0 }
        total+=value
        w=max(w,c.text_width(c.style.font,name)+c.text_width(c.style.emphasis_font,number)+46)
        append(&parts,Slice{name,number,value})
    }
    if total<=0 { return 0 }
    pitch:=c.text_height(c.style.font)+10
    radius:=clamp((width-w-60)/2,68,108)
    width=max(width,w+2*radius+60,c.text_width(c.style.emphasis_font,title)+20)
    cache.extent.x=max(cache.extent.x,x+width)
    top:=y+12
    if title!="" {
        markdown_label(c,cache,c.style.emphasis_font,title,{x+12,top},c.style.colors[.TITLE_TEXT])
        top+=pitch+4
    }
    h:=max(2*radius,pitch*i32(len(parts)))
    center:=Vec2{x+(width-w-32)/2,top+h/2}
    legend:=center+Vec2{radius+32,-pitch*i32(len(parts))/2}
    palette:=MERMAID_COLORS
    angle:= -0.5*math.PI
    for part,i in parts {
        color:=palette[i]
        arc:=2*math.PI*part.value/total
        count:=1+int(arc*f64(radius)/6)
        p:=center+Vec2{i32(math.round(math.cos(angle)*f64(radius))),i32(math.round(math.sin(angle)*f64(radius)))}
        for j in 1..=count {
            a:=angle+arc*f64(j)/f64(count)
            q:=center+Vec2{i32(math.round(math.cos(a)*f64(radius))),i32(math.round(math.sin(a)*f64(radius)))}
            mermaid_triangle(cache,center,p,q,color)
            p=q
        }
        angle+=arc
        markdown_box(cache,{legend.x,legend.y+4,12,12},color,3)
        markdown_label(c,cache,c.style.font,part.name,legend+Vec2{22,0},c.style.colors[.TEXT])
        right:=legend.x+w-c.text_width(c.style.emphasis_font,part.number)
        markdown_label(c,cache,c.style.emphasis_font,part.number,{right,legend.y},color)
        legend.y+=pitch
    }
    return top+h+14-y
}
