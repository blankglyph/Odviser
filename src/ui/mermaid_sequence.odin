package ui

import "core:strings"

Sequence_Event :: struct {
    text:string,
    from,to,depth:int,
    group,dashed,arrow:bool,
    note:enum {None,Over,Left,Right},
}

sequence_actor :: proc(actors:^[dynamic]string,ids:^map[string]int,raw:string) -> int {
    name:=strings.trim_space(raw)
    if name=="" || strings.contains_any(name,":<>+-") { return -1 }
    if idx,ok:=ids[name]; ok { return idx }
    if len(actors)>=32 { return -1 }
    idx:=len(actors)
    ids[name]=idx
    append(actors,name)
    return idx
}

sequence_parse :: proc(lines:[]string,actors:^[dynamic]string,events:^[dynamic]Sequence_Event) -> bool {
    ids:=make(map[string]int)
    depth:=0
    for line in lines {
        rest:=line
        word,_:=strings.fields_iterator(&rest)
        rest=strings.trim_space(rest)
        switch word {
        case "participant","actor":
            alias:=rest
            if at:=strings.index(rest," as "); at>=0 {
                alias=strings.trim_space(rest[at+4:])
                rest=rest[:at]
            }
            id:=sequence_actor(actors,&ids,rest)
            if id<0 || alias=="" { return false }
            actors[id]=alias
        case "Note","note":
            colon:=strings.index_byte(rest,':')
            if colon<=0 { return false }
            e:=Sequence_Event{text=strings.trim_space(rest[colon+1:])}
            if e.text=="" { return false }
            target:=strings.trim_space(rest[:colon])
            switch {
            case strings.has_prefix(target,"over "): e.note=.Over; target=target[5:]
            case strings.has_prefix(target,"left of "): e.note=.Left; target=target[8:]
            case strings.has_prefix(target,"right of "): e.note=.Right; target=target[9:]
            case: return false
            }
            if comma:=strings.index_byte(target,','); comma>=0 {
                if e.note!=.Over || strings.contains(target[comma+1:],",") { return false }
                e.from=sequence_actor(actors,&ids,target[:comma])
                e.to=sequence_actor(actors,&ids,target[comma+1:])
            } else {
                e.from=sequence_actor(actors,&ids,target)
                e.to=e.from
            }
            if e.from<0 || e.to<0 { return false }
            append(events,e)
        case "alt","opt","loop","else","end":
            if word=="else" || word=="end" { depth-=1 }
            if depth<0 || depth>=8 || word=="end" && rest!="" { return false }
            append(events,Sequence_Event{text=line,group=true,depth=depth})
            if word!="end" { depth+=1 }
        case:
            colon:=strings.index_byte(line,':')
            if colon<1 { return false }
            at:=strings.index_byte(line[:colon],'-')
            if at<1 { return false }
            s:=line[at:colon]
            dashed:=strings.has_prefix(s,"--")
            s=s[2:] if dashed else s[1:]
            arrow:=strings.has_prefix(s,">>")
            if !strings.has_prefix(s,">") { return false }
            s=s[2:] if arrow else s[1:]
            from:=sequence_actor(actors,&ids,line[:at])
            to:=sequence_actor(actors,&ids,s)
            if from<0 || to<0 { return false }
            append(events,Sequence_Event{text=strings.trim_space(line[colon+1:]),from=from,to=to,dashed=dashed,arrow=arrow})
        }
    }
    return depth==0 && len(actors)>0 && len(events)>0
}

mermaid_sequence :: proc(c:^Context,cache:^Markdown_Layout,lines:[]string,x,y,width:i32) -> i32 {
    actors:=make([dynamic]string)
    events:=make([dynamic]Sequence_Event)
    if !sequence_parse(lines,&actors,&events) { return 0 }
    step:=clamp((width-8)/i32(len(actors)),148,310)
    span:=step*i32(len(actors))
    before,after:=i32(0),i32(0)
    for e in events {
        if e.note==.Left && e.from==0 { before=step/2 }
        if e.note==.Right && e.from==len(actors)-1 { after=step/2 }
    }
    left:=x+max(4,(width-span-before-after)/2)+before
    cache.extent.x=max(cache.extent.x,left+span+after+4)
    names:=make([]Mermaid_Text,len(actors))
    h:=i32(0)
    for name,i in actors {
        names[i]=mermaid_text(c,cache,name,step-30)
        h=max(h,names[i].h+16)
    }
    first:=left+step/2
    top:=y+10
    for label,i in names {
        cx:=first+i32(i)*step
        markdown_box(cache,{cx-step/2+5,top,step-10,h},c.style.colors[.SELECTION_BG],5)
        mermaid_caption(c,cache,label,{cx,top+h/2},c.style.colors[.TITLE_TEXT])
    }
    top+=h
    for e in events {
        if e.group {
            pad:=min(i32(e.depth)*14,span/4)
            label:=mermaid_text(c,cache,e.text,span-2*pad-12)
            markdown_box(cache,{left+pad,top+5,span-2*pad,label.h+8},c.style.colors[.TITLE_BG],4)
            mermaid_caption(c,cache,label,{left+span/2,top+9+label.h/2},MERMAID_COLORS[2])
            top+=label.h+18
            continue
        }
        from,to:=first+i32(e.from)*step,first+i32(e.to)*step
        if e.note!=.None {
            mid:=(from+to)/2
            if e.note==.Left { mid-=step/2 }
            if e.note==.Right { mid+=step/2 }
            w:=abs(to-from)+step-18
            label:=mermaid_text(c,cache,e.text,w-18)
            bottom:=top+label.h+26
            for _,i in actors {
                cx:=first+i32(i)*step
                markdown_box(cache,{cx,top,1,bottom-top},c.style.colors[.BORDER])
            }
            markdown_box(cache,{mid-w/2,top+6,w,label.h+14},c.style.colors[.TITLE_BG],4)
            markdown_box(cache,{mid-w/2,top+8,3,label.h+10},MERMAID_COLORS[2])
            mermaid_caption(c,cache,label,{mid,top+13+label.h/2},MERMAID_COLORS[2])
            top=bottom
            continue
        }
        half:=max(step,abs(to-from))/2
        label:=mermaid_text(c,cache,e.text,2*half-18)
        mid:=(from+to)/2
        mermaid_caption(c,cache,label,{mid,top+6+label.h/2},c.style.colors[.TEXT])
        row:=top+label.h+12
        bottom:=row+10
        color:=c.style.colors[.SECONDARY_TEXT] if e.dashed else c.style.colors[.ACCENT]
        dir:=i32(1) if from<to else i32(-1)
        if from==to {
            mermaid_segment(cache,{from,row},{from+36,row},color)
            mermaid_segment(cache,{from+36,row},{from+36,row+14},color)
            row+=14; bottom+=14; from+=36
        }
        for _,i in actors {
            cx:=first+i32(i)*step
            start:=top+label.h+9 if abs(cx-mid)<label.w/2+4 else top
            markdown_box(cache,{cx,start,1,bottom-start},c.style.colors[.BORDER])
        }
        n:=abs(to-from)-6
        for i:=i32(0); i<n; i+=12 {
            end:=n if !e.dashed else min(i+6,n)
            mermaid_segment(cache,{from+dir*i,row},{from+dir*end,row},color)
            if !e.dashed { break }
        }
        if e.arrow { mermaid_arrow(cache,{to,row},{dir,0},color) }
        else { mermaid_segment(cache,{to-dir*6,row},{to,row},color) }
        top=bottom
    }
    return top+12-y
}
