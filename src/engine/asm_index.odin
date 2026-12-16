package engine

import "core:fmt"
import "core:slice"
import "core:strings"

// A source index for literal NASM labels. No instruction decoding, build
// commands or inferred function boundaries are needed for navigation.
Asm_Index :: struct {
    files:map[string]^Asm_Source,
    labels:[dynamic]Asm_Label,
    bindings:map[Source_Location][]int, // Odin declaration -> candidate label indices
}
Asm_Label :: struct {
    key,name:string, // Local names include the enclosing label for bookmarks.
    source:Source_Location,
    code,exported:bool,
    parent:int, // File-local outline index, -1 for an ordinary label.
    bindings:[dynamic]string,
}
Asm_Source :: struct {
    path,text:string,
    tokens:[dynamic]Asm_Token,
    labels:[dynamic]int,
    links:map[int]Asm_Target,
    partial:bool,
}
Asm_Target :: struct { label:^Asm_Label, odin_key:string, linker_symbol:^LD_Symbol }
Asm_Token :: struct { start,end:int, kind:Asm_Token_Kind }
Asm_Token_Kind :: enum { Identifier,Label,Instruction,Directive,Register,Number,String,Comment,Punctuation }

asm_source_path :: proc(path:string) -> bool {
    return len(path)>=4 && strings.equal_fold(path[len(path)-4:],".asm")
}

asm_source :: proc(c:^Catalog,path:string) -> ^Asm_Source {
    if c==nil || c.asm_index==nil || !asm_source_path(path) { return nil }
    files:=c.asm_index.files
    if src:=files[path]; src!=nil { return src }
    context.allocator=context.temp_allocator
    canonical:=canonical_path(path)
    when ODIN_OS==.Windows {
        for key,src in files { if strings.equal_fold(key,canonical) { return src } }
    }
    return files[canonical]
}

asm_name_char :: proc(ch:u8) -> bool {
    return ch>='a' && ch<='z' || ch>='A' && ch<='Z' || ch>='0' && ch<='9' ||
           ch=='_' || ch=='.' || ch=='?' || ch=='$' || ch=='@' || ch=='#' || ch=='~'
}

// Fold instruction and register names only. Most input is already lowercase.
asm_keyword :: proc(word:string) -> string {
    for ch in transmute([]u8)word {
        if ch>='A' && ch<='Z' { return strings.to_lower(word,context.temp_allocator) }
    }
    return word
}

asm_register :: proc(lower:string) -> bool {
    if len(lower)<2 || len(lower)>5 { return false }
    switch lower {
    case "rax","rbx","rcx","rdx","rsi","rdi","rbp","rsp","rip",
         "eax","ebx","ecx","edx","esi","edi","ebp","esp","eip",
         "ax","bx","cx","dx","si","di","bp","sp","ip","cs","ds","es","fs","gs","ss",
         "al","bl","cl","dl","ah","bh","ch","dh","sil","dil","bpl","spl": return true
    }
    i:=len(lower)
    if lower[0]=='r' && (lower[i-1]=='d' || lower[i-1]=='w' || lower[i-1]=='b') { i-=1 }
    end:=i
    for i>0 && lower[i-1]>='0' && lower[i-1]<='9' { i-=1 }
    if i==end { return false }
    switch lower[:i] {
    case "r","cr","dr","st","mm","xmm","ymm","zmm","k": return true
    }
    return false
}

asm_tokenize_line :: proc(src:^Asm_Source,start,end:int) -> []Asm_Token {
    text:=src.text
    first:=len(src.tokens)
    for i:=start; i<end; {
        at:=i; ch:=text[i]; i+=1
        if ch==' ' || ch=='\t' || ch=='\r' { continue }
        kind:=Asm_Token_Kind.Punctuation
        if ch==';' { kind=.Comment; i=end }
        else if ch=='"' || ch=='\'' || ch=='`' {
            kind=.String
            for i<end {
                c:=text[i]; i+=1
                if c==ch { break }
                if ch=='`' && c=='\\' && i<end { i+=1 }
            }
        } else if asm_name_char(ch) || ch=='%' {
            kind=.Identifier
            if ch=='%' { kind=.Directive }
            if ch>='0' && ch<='9' { kind=.Number }
            for i<end && asm_name_char(text[i]) { i+=1 }
        } else {
            // Keep a non-ASCII character in one display span.
            for i<end && text[i]&0xc0==0x80 { i+=1 }
        }
        append(&src.tokens,Asm_Token{at,i,kind})
    }
    last:=len(src.tokens)
    if last>first && src.tokens[last-1].kind==.Comment { last-=1 }
    return src.tokens[first:last]
}

Asm_Scan :: struct {
    src:^Asm_Source,
    index:^Asm_Index,
    code:bool,
    depth:int,
    parent:int,
    scope:string,
    globals,externs,uncertain:map[string]bool,
    sites:map[string]int, // One-based, -1 for a duplicate.
    refs:[dynamic]Asm_Reference,
}
Asm_Reference :: struct { offset:int,name:string }

asm_scan_line :: proc(s:^Asm_Scan,start,end,line:int) {
    src:=s.src
    tokens:=asm_tokenize_line(src,start,end)
    if len(tokens)==0 { return }
    text:=src.text
    at:=0
    first:=text[tokens[0].start:tokens[0].end]
    if tokens[0].kind==.Directive {
        src.partial=true
        op:=asm_keyword(first)
        if strings.has_prefix(op,"%if") || op=="%rep" || op=="%macro" || op=="%imacro" { s.depth+=1 }
        if op=="%endif" || op=="%endrep" || op=="%endmacro" { s.depth=max(0,s.depth-1) }
        return
    }
    for t in tokens { if t.kind==.Directive { src.partial=true; return } }
    if first=="[" && len(tokens)>2 && text[tokens[len(tokens)-1].start]==']' {
        // NASM also accepts the primitive forms [section .data], [global ...].
        tokens=tokens[1:len(tokens)-1]
        first=text[tokens[0].start:tokens[0].end]
    }
    if len(tokens)>1 && tokens[0].kind==.Identifier && text[tokens[1].start]==':' {
        if s.index==nil {
            // A fragment may start with a local label outside its enclosing scope.
            tokens[0].kind=.Label
        } else {
            if s.depth>0 {
                name:=cat(s.scope,first) if first[0]=='.' else first
                s.uncertain[name]=true
                return
            }
            id:=&tokens[0]; id.kind=.Label
            parent:= -1
            name:=first
            if first[0]=='.' {
                if s.parent<0 { src.partial=true; return }
                parent=s.parent; name=cat(s.scope,first)
            } else { s.scope=first; s.parent=len(src.labels) }
            loc:=Source_Location{src.path,line,id.start-start+1,id.start,id.end}
            i:=len(s.index.labels)
            key:=fmt.aprintf("asm:%s:%s:%d",src.path,name,id.start)
            append(&s.index.labels,Asm_Label{key=key,name=name,source=loc,code=s.code,parent=parent})
            append(&src.labels,i)
            s.sites[name]= -1 if name in s.sites else i+1
        }
        at=2
    }
    if at>=len(tokens) || tokens[at].kind!=.Identifier { return }
    op:=asm_keyword(text[tokens[at].start:tokens[at].end])
    tokens[at].kind=.Directive
    switch op {
    case "section","segment":
        if s.depth>0 { return }
        if at+1<len(tokens) {
            t:=tokens[at+1]; section:=text[t.start:t.end]
            s.code=strings.equal_fold(section,".text") || strings.equal_fold(section,"text")
        }
        return
    case "global","extern":
        if s.index==nil || s.depth>0 { return }
        for i:=at+1; i<len(tokens); i+=1 {
            t:=tokens[i]
            if t.kind!=.Identifier { continue }
            if i>at+1 && text[tokens[i-1].start]!=',' { continue }
            name:=text[t.start:t.end]
            if op=="global" { s.globals[name]=true } else { s.externs[name]=true }
            append(&s.refs,Asm_Reference{t.start,name})
        }
        return
    case "bits","default","align","alignb","org","cpu": return
    case "db","dw","dd","dq","dt","resb","resw","resd","resq","equ":
        if s.index!=nil && at==2 { s.index.labels[len(s.index.labels)-1].code=false }
    case: tokens[at].kind=.Instruction
    }
    for &t in tokens[at+1:] {
        if t.kind!=.Identifier { continue }
        name:=text[t.start:t.end]
        keyword:=asm_keyword(name)
        if asm_register(keyword) { t.kind=.Register; continue }
        switch keyword {
        case "near","far","short","rel","abs","byte","word","dword","qword","oword","strict":
            t.kind=.Directive; continue
        }
        if s.index==nil { continue }
        // Literal references such as "jmp trap_entry" inside %rep are
        // navigable even though generated labels and their scope are unknown.
        if name[0]=='.' {
            if s.depth>0 || s.parent<0 { continue }
            name=cat(s.scope,name)
        }
        append(&s.refs,Asm_Reference{t.start,name})
    }
}

// An absent index requests token classification only, without navigation data.
asm_scan :: proc(s:^Asm_Scan,job:^Job=nil) -> bool {
    text:=s.src.text
    start,line:=0,1
    for start<len(text) {
        if job!=nil && line%256==0 && is_stopping(job) { return false }
        length:=strings.index_byte(text[start:],'\n')
        end:=start+length if length>=0 else len(text)
        asm_scan_line(s,start,end,line)
        start=end+1; line+=1
    }
    return true
}

index_editor_asm_sources :: proc(c:^Catalog,paths:[]string,job:^Job) {
    index:=new(Asm_Index)
    scans:[dynamic]Asm_Scan
    index_stage(job,.ASM_Files,len(paths))
    slice.sort(paths)
    for path in paths {
        if is_stopping(job) { return }
        defer index_advance(job)
        path:=canonical_path(path)
        text,ok:=read_editor_index_source(c,path,"assembly source")
        if !ok { continue }
        src:=new(Asm_Source); src.path=path; src.text=text
        index.files[path]=src
        s:=Asm_Scan{src=src,index=index,code=true,parent= -1}
        if !asm_scan(&s,job) { return }
        append(&scans,s)
    }
    if len(scans)==0 { return }
    c.asm_index=index
    resolve_asm_sources(c,scans[:],job)
}
