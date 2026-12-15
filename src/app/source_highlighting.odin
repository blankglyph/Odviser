package main

import "core:mem"
import tokenizer "core:odin/tokenizer"
import "core:slice"
import "core:strings"
import ui "../ui"
import e "../engine"

Source_Highlight_Kind :: enum {
    Text, Keyword, Type, Procedure, String, Number, Constant, Comment, Directive, Operator, Punctuation,
}

Source_Highlight_Span :: struct {
    start,end:int, // Byte offsets in the displayed line, not the original source.
    kind:Source_Highlight_Kind,
    offset,end_offset:int, // Byte range in the fragment, before tabs are expanded.
    token_offset:int, // One-based byte position in the original fragment for linkable tokens.
    x,width:f32, // Measured once with the Source font when the selection changes.
}

Source_Highlight_Token :: struct {
    token:tokenizer.Token,
    end:int,
    kind:Source_Highlight_Kind,
}

source_highlight_color :: proc(kind:Source_Highlight_Kind) -> ui.Color {
    switch kind {
    case .Text:        return {224,230,239,255}
    case .Keyword:     return {197,134,192,255}
    case .Type:        return {78,201,176,255}
    case .Procedure:   return {220,220,170,255}
    case .String:      return {206,145,120,255}
    case .Number:      return {181,206,168,255}
    case .Constant:    return {86,156,214,255}
    case .Comment:     return {106,153,85,255}
    case .Directive:   return {209,163,103,255}
    case .Operator:    return {212,212,212,255}
    case .Punctuation: return {145,159,180,255}
    }
    return {224,230,239,255}
}

source_highlight_builtin_type :: proc(name:string) -> bool {
    switch name {
    case "bool","b8","b16","b32","b64","byte","rune","int","uint","uintptr",
         "i8","i16","i32","i64","i128","u8","u16","u32","u64","u128",
         "i16le","i32le","i64le","i128le","u16le","u32le","u64le","u128le",
         "i16be","i32be","i64be","i128be","u16be","u32be","u64be","u128be",
         "f16","f32","f64","f16le","f32le","f64le","f16be","f32be","f64be",
         "complex32","complex64","complex128","quaternion64","quaternion128","quaternion256",
         "string","cstring","rawptr","any": return true
    }
    return false
}

source_highlight_token_kind :: proc(token:tokenizer.Token) -> Source_Highlight_Kind {
    #partial switch token.kind {
    case .Comment: return .Comment
    case .String,.Rune: return .String
    case .Integer,.Float,.Imag: return .Number
    case .File_Tag,.Hash,.At: return .Directive
    case .Typeid: return .Type
    case .Ident:
        if source_highlight_builtin_type(token.text) { return .Type }
        if token.text=="true" || token.text=="false" || token.text=="nil" { return .Constant }
    case .Open_Paren,.Close_Paren,.Open_Bracket,.Close_Bracket,.Open_Brace,.Close_Brace,
         .Colon,.Semicolon,.Period,.Comma: return .Punctuation
    }
    if tokenizer.is_keyword(token.kind) { return .Keyword }
    if tokenizer.is_operator(token.kind) { return .Operator }
    return .Text
}

source_highlight_next_token :: proc(tokens:[]Source_Highlight_Token,index:int) -> int {
    next:=index+1
    for next<len(tokens) && tokens[next].token.kind==.Comment { next+=1 }
    return min(next,len(tokens))
}

source_highlight_append_span :: proc(spans:^[dynamic]Source_Highlight_Span,start,end:int,kind:Source_Highlight_Kind,token_offset:=0) {
    if end<=start { return }
    if len(spans)>0 {
        previous:=&spans[len(spans)-1]
        if previous.end==start && previous.kind==kind && previous.token_offset==0 && token_offset==0 { previous.end=end; return }
    }
    append(spans,Source_Highlight_Span{start=start,end=end,kind=kind,token_offset=token_offset})
}

// Tokenize the complete display text so nested comments and multiline strings
// retain their state across lines. Original source bytes remain in Source_Content.
source_highlight_lines :: proc(text:string,allocator:=context.allocator) -> (lines:[]string,highlights:[][]Source_Highlight_Span) {
    tokens:=make([dynamic]Source_Highlight_Token,allocator=context.temp_allocator)
    defer delete(tokens)
    lexer:tokenizer.Tokenizer
    tokenizer.init(&lexer,text,"",nil)
    for {
        token:=tokenizer.scan(&lexer)
        if token.kind==.EOF { break }
        // Scanner offsets also preserve incomplete tokens and comment spelling.
        end:=clamp(lexer.offset,token.pos.offset,len(text))
        if end>token.pos.offset { append(&tokens,Source_Highlight_Token{token=token,end=end,kind=source_highlight_token_kind(token)}) }
    }
    types:=make(map[string]bool,context.temp_allocator); defer delete(types)
    for &item,index in tokens {
        if item.token.kind!=.Ident { continue }
        first:=source_highlight_next_token(tokens[:],index)
        second:=source_highlight_next_token(tokens[:],first)
        third:=source_highlight_next_token(tokens[:],second)
        if third>=len(tokens) || tokens[first].token.kind!=.Colon || tokens[second].token.kind!=.Colon { continue }
        #partial switch tokens[third].token.kind {
        case .Proc: item.kind=.Procedure
        case .Struct,.Union,.Enum,.Bit_Set,.Bit_Field,.Distinct:
            item.kind=.Type; types[item.token.text]=true
        }
    }
    for &item,index in tokens {
        if item.token.kind!=.Ident { continue }
        if index>0 && (tokens[index-1].token.kind==.Hash || tokens[index-1].token.kind==.At) { item.kind=.Directive; continue }
        if index>0 && tokens[index-1].token.kind==.Dollar { item.kind=.Type; continue }
        if item.kind!=.Text { continue }
        if types[item.token.text] { item.kind=.Type; continue }
        next:=source_highlight_next_token(tokens[:],index)
        if next<len(tokens) && tokens[next].token.kind==.Open_Paren { item.kind=.Procedure }
    }
    return source_token_lines(text,tokens[:],allocator)
}

c_source_path :: proc(path:string) -> bool {
    return strings.has_suffix(path,".c") || strings.has_suffix(path,".h")
}

// Use the same line layout, tab expansion and exact byte offsets as Odin.
// Stale bytes are displayed as plain text until the next C scan.
c_highlight_lines :: proc(src:^e.C_Source,text:string,allocator:mem.Allocator) -> ([]string,[][]Source_Highlight_Span) {
    if src==nil || src.inconsistent || text!=src.text { return source_token_lines(text,nil,allocator) }
    tokens:=make([]Source_Highlight_Token,len(src.tokens),context.temp_allocator)
    defer delete(tokens)
    for raw,i in src.tokens {
        item:=&tokens[i]
        item.token.pos.offset=raw.start; item.end=raw.end
        word:=text[raw.start:raw.end]
        switch raw.kind {
        case .Comment: item.kind=.Comment
        case .Keyword:
            item.kind=.Keyword
            switch word {
            case "int","char","float","double","short","long","signed","unsigned","void","_Bool": item.kind=.Type
            }
        case .Identifier:
            item.token.kind=.Ident
            if i>0 && text[src.tokens[i-1].start:src.tokens[i-1].end]=="#" { item.kind=.Directive }
            else if i+1<len(tokens) && text[src.tokens[i+1].start]=='(' { item.kind=.Procedure }
            else if word=="NULL" || word=="true" || word=="false" { item.kind=.Constant }
        case .Literal:
            item.kind=.String if strings.contains_any(word,"\"'") else .Number
        case .Punctuation:
            item.kind=.Directive if word=="#" else .Punctuation if strings.contains("()[]{};,.",word) else .Operator
        }
    }
    return source_token_lines(text,tokens,allocator)
}

source_token_lines :: proc(text:string,tokens:[]Source_Highlight_Token,allocator:mem.Allocator) -> (lines:[]string,highlights:[][]Source_Highlight_Span) {
    lines=strings.split(text,"\n",allocator)
    highlights=make([][]Source_Highlight_Span,len(lines),allocator)
    // Grow one scratch list, then keep an exact-size copy of each line. Growing
    // per-line lists in a long-lived arena would keep every outgrown buffer.
    spans:=make([dynamic]Source_Highlight_Span,allocator=context.temp_allocator)
    defer delete(spans)
    token_index,line_start:=0,0
    for raw_line,index in lines {
        line:=strings.trim_suffix(raw_line,"\r")
        clear(&spans)
        line_end:=line_start+len(line); cursor:=line_start
        for token_index<len(tokens) && tokens[token_index].end<=line_start { token_index+=1 }
        for token_index<len(tokens) && cursor<line_end {
            item:=tokens[token_index]
            if item.token.pos.offset>=line_end { break }
            start:=max(cursor,item.token.pos.offset); end:=min(line_end,item.end)
            source_highlight_append_span(&spans,cursor-line_start,start-line_start,.Text)
            token_offset:=0
            if start==item.token.pos.offset && (item.token.kind==.Ident || item.token.kind==.String) { token_offset=start+1 }
            source_highlight_append_span(&spans,start-line_start,end-line_start,item.kind,token_offset)
            cursor=end
            if item.end>line_end { break }
            token_index+=1
        }
        source_highlight_append_span(&spans,cursor-line_start,len(line),.Text)
        for &span in spans {
            span.offset=line_start+span.start; span.end_offset=line_start+span.end
        }
        lines[index]=line
        if strings.contains(line,"\t") {
            extra:=0
            for &span in spans {
                tabs:=strings.count(line[span.start:span.end],"\t")
                span.start+=extra
                extra+=(len(ui.DISPLAY_TAB_SPACES)-1)*tabs
                span.end+=extra
            }
            lines[index]=ui.expand_display_tabs(line,allocator)
        }
        highlights[index]=slice.clone(spans[:],allocator)
        line_start+=len(raw_line)+1
    }
    return
}
