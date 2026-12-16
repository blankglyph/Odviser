package main

import "core:encoding/json"
import "core:strings"
import "core:text/scanner"
import e "../engine"

// Read fragments lexically. A draft can end anywhere, including mid-token.
snippet_scanner :: proc(text:string) -> (s:scanner.Scanner) {
    scanner.init(&s,text)
    s.error=proc(_:^scanner.Scanner,_:string) {}
    s.flags={.Scan_Idents,.Scan_Ints,.Scan_Floats,.Scan_C_Int_Prefixes}
    return
}

// Produce the same token categories the Source view receives from libclang,
// without creating a translation unit or following includes.
c_snippet_tokens :: proc(src:^e.C_Source) {
    s:=snippet_scanner(src.text)
    s.flags=scanner.C_Like_Tokens-{.Skip_Comments,.Scan_Raw_Strings}
    s.whitespace=scanner.C_Whitespace
    for {
        token:=scanner.scan(&s)
        if token==scanner.EOF { break }
        kind:=e.C_Token_Kind.Punctuation
        switch token {
        case scanner.Comment: kind=.Comment
        case scanner.Char,scanner.String,scanner.Int,scanner.Float: kind=.Literal
        case scanner.Ident:
            kind=.Identifier
            switch scanner.token_text(&s) {
            case "auto","break","case","char","const","continue","default","do","double","else",
                 "enum","extern","float","for","goto","if","inline","int","long","register",
                 "restrict","return","short","signed","sizeof","static","struct","switch",
                 "typedef","union","unsigned","void","volatile","while","_Alignas","_Alignof",
                 "_Atomic","_Bool","_Complex","_Generic","_Imaginary","_Noreturn","_Static_assert",
                 "_Thread_local": kind=.Keyword
            }
        }
        append(&src.tokens,e.C_Token{s.tok_pos,s.tok_end,kind})
    }
}

snippet_token :: proc(start,end:int,kind:Source_Highlight_Kind) -> Source_Highlight_Token {
    return {token={pos={offset=start}},end=end,kind=kind}
}

json_snippet_tokens :: proc(text:string) -> []Source_Highlight_Token {
    tokens:=make([dynamic]Source_Highlight_Token,allocator=context.temp_allocator)
    s:=json.make_tokenizer(text,.JSON)
    for {
        token,_:=json.get_token(&s)
        if token.kind==.EOF { break }
        kind:=Source_Highlight_Kind.Punctuation
        #partial switch token.kind {
        case .String:
            kind=.String
            if strings.has_prefix(strings.trim_left_space(text[s.offset:]),":") { kind=.Type }
        case .Integer,.Float: kind=.Number
        case .True,.False,.Null: kind=.Constant
        case .Invalid,.Ident: kind=.Text
        }
        append(&tokens,snippet_token(token.offset,s.offset,kind))
    }
    return tokens[:]
}

// The opening quote was consumed by scan. Handle both kinds of Python
// triple quotes and the shell's literal single quotes.
snippet_quoted :: proc(s:^scanner.Scanner,quote:rune,shell:bool) {
    triple:=!shell && scanner.peek(s)==quote && scanner.peek(s,1)==quote
    if triple { scanner.next(s); scanner.next(s) }
    for {
        ch:=scanner.peek(s)
        if ch==scanner.EOF || ch=='\n' && !shell && !triple { return }
        scanner.next(s)
        if ch=='\\' && !(shell && quote=='\'') {
            scanner.next(s)
        } else if ch==quote {
            if !triple { return }
            if scanner.peek(s)==quote && scanner.peek(s,1)==quote {
                scanner.next(s); scanner.next(s)
                return
            }
        }
    }
}

snippet_comment :: proc(s:^scanner.Scanner) {
    for scanner.peek(s)!=scanner.EOF && scanner.peek(s)!='\n' { scanner.next(s) }
}

python_snippet_tokens :: proc(text:string) -> []Source_Highlight_Token {
    tokens:=make([dynamic]Source_Highlight_Token,allocator=context.temp_allocator)
    s:=snippet_scanner(text)
    previous:=""
    for {
        token:=scanner.scan(&s)
        if token==scanner.EOF { break }
        start,word:=s.tok_pos,scanner.token_text(&s)
        kind:=Source_Highlight_Kind.Operator
        switch token {
        case '#': snippet_comment(&s); kind=.Comment
        case '"','\'': snippet_quoted(&s,token,false); kind=.String
        case scanner.Int,scanner.Float: kind=.Number
        case '(',')','[',']','{','}',':',';',',','.': kind=.Punctuation
        case '@': kind=.Directive
        case scanner.Ident:
            switch word {
            case "and","as","assert","async","await","break","case","class","continue","def","del",
                 "elif","else","except","finally","for","from","global","if","import","in","is",
                 "lambda","match","nonlocal","not","or","pass","raise","return","try","while",
                 "with","yield": kind=.Keyword
            case "True","False","None","Ellipsis","NotImplemented": kind=.Constant
            case "bool","bytes","bytearray","complex","dict","float","frozenset","int","list",
                 "object","set","str","tuple","type": kind=.Type
            case:
                kind=.Text
                if (scanner.peek(&s)=='"' || scanner.peek(&s)=='\'') && len(word)<=2 {
                    switch strings.to_lower(word,context.temp_allocator) {
                    case "b","f","r","u","br","rb","fr","rf": kind=.String
                    }
                } else if previous=="class" { kind=.Type }
                else if previous=="@" { kind=.Directive }
                else if previous=="def" || strings.has_prefix(strings.trim_left(text[s.tok_end:]," \t"),"(") { kind=.Procedure }
            }
        }
        append(&tokens,snippet_token(start,scanner.position(&s).offset,kind))
        previous=word
    }
    return tokens[:]
}

shell_snippet_tokens :: proc(text:string) -> []Source_Highlight_Token {
    tokens:=make([dynamic]Source_Highlight_Token,allocator=context.temp_allocator)
    s:=snippet_scanner(text)
    s.whitespace-={'\n'}
    command:=true
    for {
        token:=scanner.scan(&s)
        if token==scanner.EOF { break }
        start:=s.tok_pos
        kind:=Source_Highlight_Kind.Text
        next_command:=false
        switch token {
        case '\n': command=true; continue
        case '#':
            if start==0 || text[start-1]<=' ' || strings.index_byte(";|&()",text[start-1])>=0 {
                snippet_comment(&s); kind=.Comment
            }
        case '\\': scanner.next(&s)
        case '"','\'','`': snippet_quoted(&s,token,true); kind=.String
        case '$':
            kind=.Constant
            switch scanner.peek(&s) {
            case '{':
                for scanner.peek(&s)!=scanner.EOF && scanner.peek(&s)!='\n' {
                    if scanner.next(&s)=='}' { break }
                }
            case '0'..='9','@','*','#','?','-','$','!': scanner.next(&s)
            case '_','a'..='z','A'..='Z': scanner.scan(&s)
            }
        case scanner.Int,scanner.Float: kind=.Number
        case '|',';','&','(': kind=.Operator; next_command=true
        case '<','>','=': kind=.Operator
        case ')','[',']','{','}': kind=.Punctuation
        case scanner.Ident:
            switch scanner.token_text(&s) {
            case "if","then","elif","else","while","until","do": kind=.Keyword; next_command=true
            case "fi","for","in","done","case","esac","function","select","return","break","continue": kind=.Keyword
            case "export","local","readonly","declare","source","unset": kind=.Directive
            case "true","false": kind=.Constant
            case:
                if scanner.peek(&s)=='=' { kind=.Constant }
                else if command || scanner.peek(&s)=='(' { kind=.Procedure }
            }
        }
        append(&tokens,snippet_token(start,scanner.position(&s).offset,kind))
        command=next_command
    }
    return tokens[:]
}
