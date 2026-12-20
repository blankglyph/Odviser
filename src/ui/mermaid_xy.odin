package ui

import "core:math"
import "core:strconv"
import "core:strings"

// Categorical X axis with one bar or line series. Preserve the input numbers
// as labels, including any decimal precision the author chose.
mermaid_xy :: proc(c:^Context,cache:^Markdown_Layout,lines:[]string,x,y,width:i32) -> i32 {
    title,unit:="",""
    low,high:="",""
    names,values:[]string
    bars:=false
    for line in lines {
        rest:=line
        kind,_:=strings.fields_iterator(&rest)
        rest=strings.trim_space(rest)
        switch kind {
        case "title": title=mermaid_unquote(rest)
        case "y-axis":
            if strings.has_prefix(rest,"\"") {
                end:=strings.index_byte(rest[1:],'"')
                if end<0 { return 0 }
                unit=rest[1:end+1]
                rest=strings.trim_space(rest[end+2:])
            }
            if rest!="" {
                at:=strings.index(rest,"-->")
                if at<0 { return 0 }
                low=strings.trim_space(rest[:at])
                high=strings.trim_space(rest[at+3:])
                if low=="" || high=="" { return 0 }
            }
        case "x-axis","bar","line":
            if len(rest)<3 || rest[0]!='[' || rest[len(rest)-1]!=']' { return 0 }
            items:=strings.split(rest[1:len(rest)-1],",")
            if len(items)>128 { return 0 }
            for &item in items {
                item=mermaid_unquote(item)
                if item=="" { return 0 }
            }
            if kind=="x-axis" { names=items }
            else {
                if len(values)>0 { return 0 }
                values=items
                bars=kind=="bar"
            }
        case: return 0
        }
    }
    if len(values)==0 || len(names)>0 && len(names)!=len(values) { return 0 }
    numbers:=make([]f64,len(values))
    lo,hi:=f64(0),f64(0)
    if low!="" {
        a,ok1:=strconv.parse_f64(low)
        b,ok2:=strconv.parse_f64(high)
        if !ok1 || !ok2 || !(a<b && a>= -1e100 && b<=1e100) { return 0 }
        lo,hi=a,b
    }
    font:=c.style.font
    pad:=max(c.text_width(font,low),c.text_width(font,high))+18
    step:=clamp((width-pad-10)/i32(len(values)),54,138)
    for value,i in values {
        n,ok:=strconv.parse_f64(value)
        if !ok || !(n>= -1e100 && n<=1e100) { return 0 }
        numbers[i]=n
        if low=="" { lo=min(lo,n); hi=max(hi,n) }
        else if n<lo || n>hi { return 0 }
        step=max(step,c.text_width(font,value)+16)
        if len(names)>0 { step=max(step,c.text_width(font,names[i])+16) }
    }
    if lo==hi { hi=1 }
    span:=i32(len(values))*step
    left:=x+pad+max(0,(width-pad-span)/2)
    top:=y+10
    height:=c.text_height(font)
    for heading,i in ([2]string{title,unit}) {
        if heading=="" { continue }
        face:=c.style.emphasis_font if i==0 else font
        markdown_label(c,cache,face,heading,{x+10,top},c.style.colors[.TITLE_TEXT])
        top+=height+4
        cache.extent.x=max(cache.extent.x,x+20+c.text_width(face,heading))
    }
    cache.extent.x=max(cache.extent.x,left+span+6)
    top+=height+12
    bottom:=top+168
    zero:=bottom-i32(math.round(168*(clamp(f64(0),lo,hi)-lo)/(hi-lo)))
    for label,i in ([2]string{high,low}) {
        if label!="" {
            markdown_label(c,cache,font,label,{left-8-c.text_width(font,label),top+i32(i)*168-height/2},c.style.colors[.SECONDARY_TEXT])
        }
    }
    markdown_box(cache,{left,top,1,169},c.style.colors[.BORDER])
    markdown_box(cache,{left,zero,span,1},c.style.colors[.SCROLL_THUMB])
    prev:Vec2
    for n,i in numbers {
        cx:=left+i32(i)*step+step/2
        cy:=bottom-i32(math.round(168*(n-lo)/(hi-lo)))
        color:=c.style.colors[.ACCENT]
        if bars {
            if cy!=zero { markdown_box(cache,{cx-step/4,min(cy,zero),step/2,abs(cy-zero)},color,3) }
        } else {
            point:=Vec2{cx,cy}
            if i>0 {
                offset:=Vec2{0,1}
                if abs(prev.y-cy)>step { offset=Vec2{1,0} }
                mermaid_triangle(cache,prev-offset,prev+offset,point-offset,color)
                mermaid_triangle(cache,prev+offset,point+offset,point-offset,color)
            }
            markdown_box(cache,{cx-4,cy-4,8,8},color,4)
            prev=point
        }
        pos:=cy-height-7 if bars else top-height-7
        if bars && cy>zero { pos=cy+5 }
        markdown_label(c,cache,font,values[i],{cx-c.text_width(font,values[i])/2,pos},c.style.colors[.TEXT])
        if len(names)>0 {
            markdown_label(c,cache,font,names[i],{cx-c.text_width(font,names[i])/2,bottom+height+10},c.style.colors[.SECONDARY_TEXT])
        }
    }
    return bottom-y+height*2+24
}
