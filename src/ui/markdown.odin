package ui

import "core:mem"
import "core:slice"
import "core:strings"

// Formatting only affects display lines and draw commands.
Markdown_Fonts :: struct { title,subtitle,code,italic,bold_italic:Font, fit:Text_Fit }
Markdown_Style :: bit_set[enum { Strong,Italic,Strike,Code,Link,Image }]
Markdown_Span :: struct { text:string, style:Markdown_Style }
Markdown_Document :: struct { lines:[]string, fences:[]Markdown_Fence }
Markdown_Fence :: struct {
    start,end:int, // Content line range, excluding both markers.
    language:string,
    colors:[][]Markdown_Code_Span, // Optional, supplied by the caller.
}
// Contiguous runs end at byte offsets in the tab-expanded display line.
Markdown_Code_Span :: struct { end:int, color:Color }

markdown_run :: proc(s:string,ch:u8) -> int {
    n:=0
    for n<len(s) && s[n]==ch { n+=1 }
    return n
}

markdown_word_byte :: proc(b:u8) -> bool {
    return b>='a' && b<='z' || b>='A' && b<='Z' || b>='0' && b<='9' || b>=128
}

// Retain opening delimiters as ordinary text until a closing marker is
// found. This keeps incomplete drafts readable and protects snake_case names.
Markdown_Link :: struct { first,last:int, path:string }
markdown_spans :: proc(s:string,links:^[dynamic]Markdown_Link=nil) -> []Markdown_Span {
    spans:=make([dynamic]Markdown_Span,allocator=context.temp_allocator)
    open:[32]int
    depth,start,i:=0,0,0
    for i<len(s) {
        ch:=s[i]
        end:=i+1
        if ch=='\\' && end<len(s) && s[end]>' ' && !markdown_word_byte(s[end]) {
            if start<i { append(&spans,{s[start:i],{}}) }
            start=end; i=end+1; continue
        }
        if ch=='`' {
            end=i+markdown_run(s[i:],ch)
            at:=end
            for at<len(s) {
                j:=strings.index_byte(s[at:],ch)
                if j<0 { break }
                at+=j
                count:=markdown_run(s[at:],ch)
                if count==end-i {
                    if start<i { append(&spans,{s[start:i],{}}) }
                    append(&spans,{s[end:at],{.Code}})
                    start=at+count; end=start
                    break
                }
                at+=count
            }
            i=end; continue
        }
        if ch=='!' && end<len(s) && s[end]=='[' { end+=1 }
        else if ch==']' && depth>0 && (spans[open[depth-1]].text=="[" || spans[open[depth-1]].text=="![") {
            depth-=1
            // A slice type like []int should not hide a later emphasis marker.
            if end>=len(s) || s[end]!='(' { i+=1; continue }
            // Keep the destination as metadata on the visible label.
            close,level:=end+1,1
            for close<len(s) && level>0 {
                if s[close]=='(' { level+=1 }
                if s[close]==')' { level-=1 }
                close+=1
            }
            if level!=0 { i+=1; continue }
            if start<i { append(&spans,{s[start:i],{}}) }
            image:=spans[open[depth]].text=="!["
            if len(spans)==open[depth]+1 {
                append(&spans,{"Image" if image else "Link",{}})
            }
            if links!=nil {
                append(links,{open[depth]+1,len(spans),s[end+1:close-1]})
            }
            spans[open[depth]].text=""
            for &part in spans[open[depth]+1:] {
                part.style+={.Link}
                if image { part.style+={.Image} }
            }
            i=close; start=i; continue
        } else if ch=='*' || ch=='_' || ch=='~' {
            count:=min(3,markdown_run(s[i:],ch))
            if ch=='~' {
                if count<2 { i+=1; continue }
                count=2
            }
            if ch=='_' && i>0 && i+count<len(s) && markdown_word_byte(s[i-1]) && markdown_word_byte(s[i+count]) {
                i+=count; continue
            }
            if depth>0 && i>0 && s[i-1]!=' ' {
                idx:=open[depth-1]
                marker:=spans[idx].text
                if marker[0]==ch && len(marker)<=count {
                    if start<i { append(&spans,{s[start:i],{}}) }
                    style:Markdown_Style
                    if ch=='~' { style={.Strike} }
                    else {
                        if len(marker)!=2 { style+={.Italic} }
                        if len(marker)>=2 { style+={.Strong} }
                    }
                    spans[idx].text=""
                    for &part in spans[idx+1:] { part.style+=style }
                    depth-=1; i+=len(marker); start=i; continue
                }
            }
            end=i+count
            if end==len(s) || s[end]==' ' { i=end; continue }
        } else if ch!='[' { i+=1; continue }
        if depth<len(open) {
            if start<i { append(&spans,{s[start:i],{}}) }
            open[depth]=len(spans); depth+=1
            append(&spans,{s[i:end],{}})
            start=end
        }
        i=end
    }
    if start<len(s) { append(&spans,{s[start:],{}}) }
    return spans[:]
}

markdown_inline :: proc(c:^Context,cache:^Markdown_Layout,fonts:Markdown_Fonts,s:string,x,y,width:i32,base:Font,role:=Role.TEXT) -> i32 {
    height:=c.text_height(base)
    pitch:=height+c.style.spacing
    left,top:=x,y
    links:=make([dynamic]Markdown_Link,allocator=context.temp_allocator)
    spans:=markdown_spans(s,&links)
    next:=0
    for span,idx in spans {
        for next<len(links) && links[next].last<=idx { next+=1 }
        link:=""
        if next<len(links) && links[next].first<=idx { link=links[next].path }
        if span.text=="" { continue }
        font,color:=base,c.style.colors[role]
        style:=span.style
        if .Strong in style && base==c.style.font { font=c.style.emphasis_font }
        if .Italic in style { font=fonts.bold_italic if .Strong in style else fonts.italic }
        padding:i32=0
        if .Link in style { color=c.style.colors[.ACCENT] }
        if .Code in style { font=fonts.code; color=c.style.colors[.ACCENT]; padding=4 }
        full:=max(1,width-2*padding)
        remaining:=max(0,full-(left-x))
        single:=[1]Text_Line{{0,len(span.text)}}
        rows:=single[:]
        if len(span.text)>256 || c.text_width(font,span.text)>remaining {
            rows=text_lines(c,span.text,full,font,remaining,fonts.fit)
        }
        for row,index in rows {
            if index>0 { top+=pitch; left=x }
            text:=span.text[row.start:row.end]
            if text=="" { continue }
            w:=c.text_width(font,text)
            if .Code in style { markdown_box(cache,{left,top-1,w+2*padding,height+2},c.style.colors[.BASE],3) }
            markdown_label(c,cache,font,text,{left+padding,top+(height-c.text_height(font))/2},color,link,w,.Image in style)
            if .Link in style { markdown_box(cache,{left,top+height-1,w,1},color) }
            if .Strike in style { markdown_box(cache,{left,top+height/2,w,1},color) }
            left+=w+2*padding
        }
    }
    return top-y+pitch
}

markdown_list_marker :: proc(s:string) -> (marker,content:string) {
    if len(s)>1 && s[1]==' ' && (s[0]=='-' || s[0]=='*' || s[0]=='+') {
        text:=strings.trim_left_space(s[2:])
        if strings.has_prefix(text,"[ ] ") { return "☐",text[4:] }
        if strings.has_prefix(text,"[x] ") || strings.has_prefix(text,"[X] ") { return "☑",text[4:] }
        return "•",text
    }
    n:=0
    for n<len(s) && s[n]>='0' && s[n]<='9' { n+=1 }
    if n>0 && n<=9 && n+1<len(s) && (s[n]=='.' || s[n]==')') && s[n+1]==' ' {
        return s[:n+1],strings.trim_left_space(s[n+2:])
    }
    return "",s
}

markdown_rule :: proc(line:string) -> bool {
    if len(line)<3 || line[0]!='-' && line[0]!='*' && line[0]!='_' { return false }
    count:=0
    for ch in transmute([]u8)line {
        if ch==line[0] { count+=1 }
        else if ch!=' ' { return false }
    }
    return count>=3
}

// Lines and language identifiers borrow value. Keep the spelling of the first
// info-string field and leave any remaining attributes out of the identifier.
markdown_parse :: proc(value:string,allocator:=context.temp_allocator) -> Markdown_Document {
    lines:=strings.split(value,"\n",allocator)
    fences:=make([dynamic]Markdown_Fence,allocator=context.temp_allocator)
    defer delete(fences)
    for i:=0; i<len(lines); i+=1 {
        line:=strings.trim_space(lines[i])
        if len(line)<3 || line[0]!='`' && line[0]!='~' { continue }
        count:=markdown_run(line,line[0])
        if count<3 { continue }
        info:=line[count:]
        language,_:=strings.fields_iterator(&info)
        start:=i+1
        for i+=1; i<len(lines); i+=1 {
            closing:=strings.trim_space(lines[i])
            if len(closing)>=count && markdown_run(closing,line[0])==len(closing) { break }
            text:=strings.trim_suffix(lines[i],"\r")
            lines[i]=text
        }
        append(&fences,Markdown_Fence{start=start,end=i,language=language})
    }
    for &line in lines {
        if strings.contains(line,"\t") { line=expand_display_tabs(line,allocator) }
    }
    return {lines,slice.clone(fences[:],allocator)}
}

markdown_code :: proc(c:^Context,cache:^Markdown_Layout,fonts:Markdown_Fonts,lines:[]string,colors:[][]Markdown_Code_Span,line_y:[]i32,x,y,width:i32) -> i32 {
    pad:=i32(8)
    pitch:=c.text_height(fonts.code)+c.style.spacing
    top:=y+pad
    markdown_box(cache,{x,y,width,pad},c.style.colors[.BASE])
    for text,index in lines {
        line_y[index]=top
        spans:[]Markdown_Code_Span
        if index<len(colors) { spans=colors[index] }
        next:=0
        // Wrap the complete line, then intersect its color runs with each row.
        for row in text_lines(c,text,max(1,width-2*pad),fonts.code,fit=fonts.fit) {
            markdown_box(cache,{x,top,width,pitch},c.style.colors[.BASE])
            start:=row.start
            for start<row.end {
                for next<len(spans) && spans[next].end<=start { next+=1 }
                end,color:=row.end,c.style.colors[.TEXT]
                if next<len(spans) { end=min(end,spans[next].end); color=spans[next].color }
                // Measuring from the row origin avoids cumulative rounding at fractional scale.
                left:=x+pad+c.text_width(fonts.code,text[row.start:start])
                markdown_label(c,cache,fonts.code,text[start:end],{left,top},color)
                start=end
            }
            top+=pitch
        }
    }
    markdown_box(cache,{x,top,width,pad},c.style.colors[.BASE])
    return top-y+pad+6
}

// Ignore escaped separators and pipes inside inline code, e.g. bit flags.
markdown_cells :: proc(line:string) -> []string {
    s:=strings.trim_prefix(strings.trim_space(line),"|")
    cells:=make([dynamic]string,allocator=context.temp_allocator)
    start,ticks:=0,0
    for i:=0; i<len(s); i+=1 {
        if s[i]=='\\' && ticks==0 { i+=1; continue }
        if s[i]=='`' {
            n:=markdown_run(s[i:],'`')
            if ticks==0 { ticks=n } else if ticks==n { ticks=0 }
            i+=n-1
        } else if s[i]=='|' && ticks==0 {
            append(&cells,strings.trim_space(s[start:i]))
            start=i+1
        }
    }
    if start<len(s) { append(&cells,strings.trim_space(s[start:])) }
    return cells[:]
}

markdown_table :: proc(c:^Context,cache:^Markdown_Layout,fonts:Markdown_Fonts,lines:[]string,line_y:[]i32,x,y,width:i32) -> (used:int,height:i32) {
    if len(lines)<2 || !strings.contains(lines[1],"|") { return }
    separator:=markdown_cells(lines[1])
    if len(separator)<2 { return }
    for cell in separator {
        dashes:=strings.trim(cell,":")
        if len(dashes)<3 || markdown_run(dashes,'-')!=len(dashes) { return }
    }
    cols:=i32(len(separator))
    column:=max(96,width/cols)
    for line,i in lines {
        line_y[i]=y+height
        if i==1 { continue }
        cells:=markdown_cells(line)
        if len(cells)!=len(separator) { break }
        font:=c.style.emphasis_font if i==0 else c.style.font
        role:=Role.ACCENT if i==0 else Role.TEXT
        row_height:i32=0
        for text,j in cells {
            h:=markdown_inline(c,cache,fonts,text,x+column*i32(j)+6,y+height+5,column-12,font,role)
            row_height=max(row_height,h+6)
        }
        height+=row_height
        markdown_box(cache,{x,y+height-1,column*cols,1},c.style.colors[.BORDER])
        used=max(2,i+1)
    }
    if used>0 {
        cache.extent.x=max(cache.extent.x,x+column*cols)
        height+=6
    }
    return
}

// Draw a scrollable Markdown document inside the caller's current panel.
// Keep single line breaks visible for existing plain-text descriptions.
markdown :: proc{markdown_text,markdown_document}

markdown_text :: proc(c:^Context,value:string,fonts:Markdown_Fonts) {
    markdown_document(c,markdown_parse(value),fonts)
}

markdown_document :: proc(c:^Context,document:Markdown_Document,fonts:Markdown_Fonts) {
    cache:Markdown_Layout
    markdown_layout(c,&cache,document,fonts,get_layout(c).body.w,1,context.temp_allocator)
    _,_=markdown_draw(c,&cache)
}

markdown_blocks :: proc(c:^Context,cache:^Markdown_Layout,document:Markdown_Document,fonts:Markdown_Fonts) {
    left,y:=i32(4),i32(3)
    right:=cache.width-4
    lines,fences:=document.lines,document.fences
    for i:=0; i<len(lines); i+=1 {
        cache.line_y[i]=y
        if len(fences)>0 && i+1==fences[0].start {
            fence:=fences[0]
            content:=lines[fence.start:fence.end]
            positions:=cache.line_y[fence.start:fence.end]
            width:=max(1,right-left)
            height:i32
            if fence.end<len(lines) && (fence.language=="" || strings.equal_fold(fence.language,"mermaid")) {
                index:=len(document.fences)-len(fences)
                if index<len(cache.figures) && cache.figures[index].start!=0 {
                    height=markdown_figure(cache,index,left,y,width)
                } else {
                    height=markdown_diagram(c,cache,content,left,y,width)
                    if height==0 && index<len(cache.figures) && mermaid_candidate(fence.language,content) {
                        cache.figures[index]={start=fence.start,end=fence.end}
                        height=markdown_figure(cache,index,left,y,width)
                    }
                }
            }
            if height>0 {
                for &pos,j in positions { pos=y+height*i32(j)/i32(len(positions)) }
                y+=height
            } else {
                y+=markdown_code(c,cache,fonts,content,fence.colors,positions,left,y,width)
            }
            fences=fences[1:]
            i=fence.end
            if i<len(lines) { cache.line_y[i]=y }
            continue
        }
        raw:=strings.trim_suffix(lines[i],"\r")
        line:=strings.trim_space(raw)
        if line=="" { y+=9; continue }
        if markdown_rule(line) {
            markdown_box(cache,{left,y+6,max(1,right-left),1},c.style.colors[.BORDER])
            y+=14; continue
        }
        if strings.contains(line,"|") {
            end:=fences[0].start-1 if len(fences)>0 else len(lines)
            used,height:=markdown_table(c,cache,fonts,lines[i:end],cache.line_y[i:end],left,y,right-left)
            if used>0 { y+=height; i+=used-1; continue }
        }
        x:=left
        role:=Role.TEXT
        quoted:=line[0]=='>'
        if quoted {
            line=strings.trim_left_space(line[1:])
            x+=12; role=.SECONDARY_TEXT
        }
        font:=c.style.font
        level:int; underline:bool
        line,level,underline=markdown_heading(line,lines,i)
        if underline { i+=1; cache.line_y[i]=y }
        if level>0 {
            if y>3 { y+=4 }
            role=.TITLE_TEXT
            switch level {
            case 1: font=fonts.title
            case 2: font=fonts.subtitle
            case 3: font=c.style.heading_font
            case: font=c.style.emphasis_font
            }
        } else {
            indent:=i32(len(raw)-len(strings.trim_left_space(raw)))
            x+=min(indent*6,max(0,(right-x)/2))
            marker,content:=markdown_list_marker(line)
            if marker!="" {
                markdown_label(c,cache,c.style.emphasis_font,marker,{x,y},c.style.colors[.ACCENT])
                x+=max(20,c.text_width(c.style.emphasis_font,marker)+7)
                line=content
            }
        }
        h:=markdown_inline(c,cache,fonts,line,x,y,max(1,right-x),font,role)
        if quoted { markdown_box(cache,{left,y,3,h},c.style.colors[.ACCENT]) }
        y+=h
        if level>0 { y+=3 }
    }
    cache.extent.y=y
}

// Shared by the rendered page and the source outline. The caller skips fences.
markdown_heading :: proc(value:string,lines:[]string,i:int) -> (line:string,level:int,underline:bool) {
    line=value
    if line=="" { return }
    hashes:=markdown_run(line,'#')
    if hashes>0 && hashes<=6 && hashes<len(line) && line[hashes]==' ' {
        level=hashes
        line=strings.trim_left_space(line[hashes:])
        end:=strings.trim_right(line,"#")
        if strings.has_suffix(end," ") { line=strings.trim_right_space(end) }
    } else if i+1<len(lines) {
        next:=strings.trim_space(lines[i+1])
        if len(next)>=3 && (markdown_run(next,'=')==len(next) || markdown_run(next,'-')==len(next)) {
            level=1 if next[0]=='=' else 2
            underline=true
        }
    }
    return
}
