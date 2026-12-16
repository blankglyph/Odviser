package engine

import "core:fmt"
import "core:slice"
import "core:strings"

// A script describes one possible link. Sections, program headers and memory
// regions are local to it. Only named assignments can satisfy external data
// references, and only if they are unique across the project's scripts.
LD_Index :: struct {
    files:map[string]^LD_Source,
    symbols:[dynamic]LD_Symbol,
    definitions:map[string][dynamic]int,
    bindings:map[LD_Binding][]int,
}
LD_Binding :: struct { site:Source_Location, name:string }
LD_Source :: struct {
    path,text:string,
    tokens:[dynamic]LD_Token,
    symbols:[dynamic]int,
    links:map[int]LD_Target,
    partial:bool,
}
LD_Kind :: enum { Entry, Section, Assignment, Header, Region }
LD_Symbol :: struct {
    key,name,detail:string,
    source:Source_Location,
    kind:LD_Kind,
    parent:int, // File-local outline row, or -1.
    directive:int, // ENTRY keyword offset
    candidates:[dynamic]LD_Target,
    bindings:[dynamic]string,
}
LD_Target :: struct { language:enum { LD, ASM, Odin }, index:int }
LD_Token :: struct {
    text:string,
    start,line,column:int,
    kind:enum { Name, Keyword, Number, String, Comment, Punctuation, Section, Definition, Entry },
}

ld_source_path :: proc(path:string) -> bool {
    return len(path)>=3 && strings.equal_fold(path[len(path)-3:],".ld")
}

ld_source :: proc(c:^Catalog,path:string) -> ^LD_Source {
    if c==nil || c.ld_index==nil || !ld_source_path(path) { return nil }
    files:=c.ld_index.files
    if src:=files[path]; src!=nil { return src }
    context.allocator=context.temp_allocator
    canonical:=canonical_path(path)
    when ODIN_OS==.Windows {
        for key,src in files { if strings.equal_fold(key,canonical) { return src } }
    }
    return files[canonical]
}

ld_name_char :: proc(ch:u8) -> bool {
    return ch>='a' && ch<='z' || ch>='A' && ch<='Z' || ch>='0' && ch<='9' ||
           ch=='_' || ch=='.' || ch=='$'
}

// Token positions always refer to the original bytes, including CRLF. Keep
// comments for highlighting but hide them from the structural scan.
ld_tokenize :: proc(src:^LD_Source,job:^Job) {
    text:=src.text
    line,base:=1,0
    for i:=0; i<len(text); {
        start:=i; ch:=text[i]; i+=1
        if ch=='\n' {
            line+=1; base=i
            if job!=nil && line%256==0 && is_stopping(job) { return }
            continue
        }
        if ch==' ' || ch=='\r' || ch=='\t' { continue }
        tok:=LD_Token{start=start,line=line,column=start-base+1}
        if ch=='/' && i<len(text) && text[i]=='*' {
            tok.kind=.Comment
            end:=strings.index(text[i+1:],"*/")
            if end<0 { i=len(text); src.partial=true } else { i+=end+3 }
        } else if ch=='#' || ch=='/' && i<len(text) && text[i]=='/' {
            tok.kind=.Comment
            for i<len(text) && text[i]!='\n' { i+=1 }
        } else if ch=='"' {
            tok.kind=.String
            for i<len(text) && text[i]!='"' {
                if text[i]=='\\' && i+1<len(text) { i+=1 }
                i+=1
            }
            if i<len(text) { i+=1 } else { src.partial=true }
        } else if strings.has_prefix(text[start:],"/DISCARD/") {
            i=start+len("/DISCARD/")
        } else if ld_name_char(ch) {
            if ch>='0' && ch<='9' { tok.kind=.Number }
            for i<len(text) && ld_name_char(text[i]) { i+=1 }
        } else {
            tok.kind=.Punctuation
            if i<len(text) && text[i]=='=' && strings.contains_any(text[start:i],"=!<>+-*/&|") { i+=1 }
            for i<len(text) && text[i]&0xc0==0x80 { i+=1 }
        }
        tok.text=text[start:i]
        if tok.kind==.Comment || tok.kind==.String {
            for b,j in transmute([]u8)tok.text { if b=='\n' { line+=1; base=start+j+1 } }
        }
        append(&src.tokens,tok)
    }
}

ld_keyword :: proc(word:string) -> bool {
    switch word {
    case "ENTRY","SECTIONS","PHDRS","MEMORY","OUTPUT","OUTPUT_FORMAT","OUTPUT_ARCH",
         "INPUT","GROUP","INCLUDE","EXTERN","SEARCH_DIR","STARTUP","KEEP","SORT","SORT_BY_NAME",
         "SORT_BY_ALIGNMENT","NOLOAD","AT","ALIGN","ALIGNOF","SUBALIGN","BLOCK","ASSERT",
         "PROVIDE","PROVIDE_HIDDEN","HIDDEN","DEFINED","ABSOLUTE","ADDR","LOADADDR","SIZEOF",
         "SIZEOF_HEADERS","ORIGIN","LENGTH","FLAGS","FILEHDR","PT_LOAD","PT_PHDR","COMMON",
         "BYTE","SHORT","LONG","QUAD","FILL","MAX","MIN": return true
    }
    return false
}

LD_Name :: struct { kind:LD_Kind, name:string }
LD_Reference :: struct { key:LD_Name, offset:int }

// Check a possible section header once per statement. Addresses and ALIGN
// expressions can intervene between the name and the colon.
ld_section_header :: proc(tokens:[]^LD_Token,start:int) -> bool {
    colon:=false
    for i:=start+1; i<len(tokens); i+=1 {
        switch tokens[i].text {
        case "=",";","}": return false
        case ":": colon=true
        case "{": return colon
        }
    }
    return false
}

// A nil index classifies standalone text without recording symbols or references.
ld_scan :: proc(index:^LD_Index,src:^LD_Source,job:^Job=nil) {
    ld_tokenize(src,job)
    tokens:=make([dynamic]^LD_Token,0,len(src.tokens),context.temp_allocator)
    for &t in src.tokens { if t.kind!=.Comment { append(&tokens,&t) } }
    word :: proc(ts:[]^LD_Token,i:int) -> string {
        return ts[i].text if i>=0 && i<len(ts) else ""
    }
    sites:map[LD_Name]int
    refs:[dynamic]LD_Reference
    block:=""
    depth,parens:=0,0
    section:= -1
    checked_header:=false
    assignment:=false
    expression_depth:=0
    for t,i in tokens {
        if job!=nil && i%1024==0 && is_stopping(job) { return }
        w:=t.text
        prev,next:=word(tokens[:],i-1),word(tokens[:],i+1)
        switch w {
        case "{":
            if depth==0 { block=prev }
            depth+=1; assignment=false; checked_header=false
            continue
        case "}":
            if depth==0 { src.partial=true; continue }
            depth-=1; assignment=false
            if depth==1 { section= -1; checked_header=false }
            if depth==0 { block="" }
            continue
        case "(":
            parens+=1
            if expression_depth==0 {
                switch prev {
                case "ASSERT","DEFINED","ALIGN","ABSOLUTE","MAX","MIN","BYTE","SHORT","LONG","QUAD","AT","FILL":
                    expression_depth=parens
                }
            }
            continue
        case ")":
            if parens==expression_depth { expression_depth=0 }
            if parens==0 { src.partial=true } else { parens-=1 }
            continue
        case ";": assignment=false; checked_header=false; continue
        case "=","+=","-=","*=","/=","&=","|=":
            // A fill value after a section (} =0xff) has no semicolon.
            assignment=prev!="}" && prev!=">"
            continue
        }
        if t.kind!=.Name { continue }
        if ld_keyword(w) {
            t.kind=.Keyword
            if w=="INCLUDE" { src.partial=true }
            continue
        }
        if w=="." { continue }
        before:=word(tokens[:],i-2)
        expression:=assignment || expression_depth>0
        kind:=LD_Kind.Assignment
        parent:= -1
        if prev=="(" && before=="ENTRY" && next==")" {
            kind=.Entry; t.kind=.Entry
        } else if block=="PHDRS" && depth==1 && (prev=="{" || prev==";") {
            kind=.Header; t.kind=.Definition
        } else if block=="MEMORY" && depth==1 && parens==0 && (next==":" || next=="(") {
            kind=.Region; t.kind=.Definition
        } else if next=="=" && block!="MEMORY" && block!="PHDRS" && prev!=":" {
            t.kind=.Definition
            if depth==2 { parent=section }
        } else if block=="SECTIONS" && depth==1 && parens==0 && !expression && !checked_header &&
                  prev!=":" && prev!=">" {
            checked_header=true
            if !ld_section_header(tokens[:],i) { continue }
            kind=.Section; t.kind=.Section
            section=len(src.symbols)
        } else {
            if index==nil { continue }
            // Keep wildcard selectors such as *(.text .text.*) inert.
            if prev==":" && block=="SECTIONS" && depth==1 && section<0 && !expression { kind=.Header }
            else if prev==">" && block=="SECTIONS" && depth==1 && !expression { kind=.Region }
            else if prev=="(" && (before=="ADDR" || before=="LOADADDR" || before=="SIZEOF" || before=="ALIGNOF") { kind=.Section }
            else if prev=="(" && (before=="ORIGIN" || before=="LENGTH") { kind=.Region }
            else if !expression { continue }
            append(&refs,LD_Reference{{kind,w},t.start})
            continue
        }
        if index==nil { continue }
        loc:=Source_Location{src.path,t.line,t.column,t.start,t.start+len(w)}
        key:=fmt.aprintf("ld:%s:%v:%s:%d",src.path,kind,w,t.start)
        // Bound previews even when many definitions share one source line.
        end:=min(t.start+256,len(src.text))
        for end<len(src.text) && src.text[end]&0xc0==0x80 { end+=1 }
        detail,_,_:=strings.partition(src.text[t.start:end],"\n")
        sym:=LD_Symbol{key=key,name=w,kind=kind,source=loc,detail=strings.trim_space(detail),parent=parent}
        id:=len(index.symbols)
        if kind==.Entry {
            sym.directive=tokens[i-2].start
            sym.detail=src.text[sym.directive:tokens[i+1].start+1]
        } else {
            name:=LD_Name{kind,w}
            sites[name]= -1 if name in sites else id+1
            if kind==.Assignment {
                group:=index.definitions[w]; append(&group,id); index.definitions[w]=group
            }
        }
        append(&index.symbols,sym); append(&src.symbols,id)
    }
    if depth!=0 || parens!=0 { src.partial=true }
    for ref in refs {
        if id:=sites[ref.key]; id>0 { src.links[ref.offset]={.LD,id-1} }
    }
}

index_editor_ld_sources :: proc(c:^Catalog,paths:[]string,job:^Job) {
    index:=new(LD_Index)
    index_stage(job,.LD_Files,len(paths))
    slice.sort(paths)
    for path in paths {
        if is_stopping(job) { return }
        defer index_advance(job)
        path:=canonical_path(path)
        text,ok:=read_editor_index_source(c,path,"linker script")
        if !ok { continue }
        src:=new(LD_Source); src.path=path; src.text=text
        index.files[path]=src
        ld_scan(index,src,job)
    }
    if len(index.files)>0 { c.ld_index=index }
}
