package main

import "core:mem"
import "core:strings"
import e "../engine"

asm_source_definition :: proc(label:^e.Asm_Label) -> Source_Definition {
    kind:="ASM code label" if label.code else "ASM data label"
    if label.exported { kind="ASM global" if label.code else "ASM global data" }
    return {language=.ASM,key=label.key,name=label.name,kind=kind,source=label.source}
}

build_asm_source_links :: proc(c:^e.Catalog,src:^e.Asm_Source,targets:^map[int]Source_Definition) {
    for at,target in src.links {
        if target.linker_symbol!=nil {
            targets^[at]=ld_source_definition(target.linker_symbol)
        } else if target.label!=nil {
            targets^[at]=asm_source_definition(target.label)
        } else if entry:=e.unique_active_catalog_entry(c,target.odin_key); entry!=nil {
            targets^[at]=source_entry_definition(entry,c)
        }
    }
    for i in src.labels {
        label:=&c.asm_index.labels[i]
        if len(label.bindings)!=1 { continue }
        if entry:=e.unique_active_catalog_entry(c,label.bindings[0]); entry!=nil {
            targets^[label.source.offset]=source_entry_definition(entry,c)
        }
    }
}

asm_highlight_lines :: proc(src:^e.Asm_Source,text:string,allocator:mem.Allocator) -> ([]string,[][]Source_Highlight_Span) {
    if src==nil || src.text!=text { return source_token_lines(text,nil,allocator) }
    tokens:=make([]Source_Highlight_Token,len(src.tokens),context.temp_allocator)
    defer delete(tokens)
    for raw,i in src.tokens {
        item:=&tokens[i]
        item.token.pos.offset=raw.start; item.end=raw.end
        switch raw.kind {
        case .Identifier: item.token.kind=.Ident
        case .Label: item.token.kind=.Ident; item.kind=.Procedure
        case .Instruction: item.kind=.Keyword
        case .Register: item.kind=.Type
        case .Directive: item.kind=.Directive
        case .Number: item.kind=.Number
        case .String: item.kind=.String
        case .Comment: item.kind=.Comment
        case .Punctuation: item.kind=.Punctuation
        }
    }
    return source_token_lines(text,tokens,allocator)
}

asm_outline_symbols :: proc(c:^e.Catalog,src:^e.Asm_Source,text:string,allocator:mem.Allocator) -> (symbols:[dynamic]Source_Outline_Symbol,err:string) {
    if src==nil || src.text!=text { return nil,"Refresh the index to show ASM labels for this file." }
    context.allocator=allocator
    path:=strings.clone(src.path)
    for i in src.labels {
        label:=&c.asm_index.labels[i]
        d:=asm_source_definition(label)
        loc:=d.source; loc.file=path
        name:=strings.clone(d.name)
        display:=name
        if label.exported { display=e.cat("global ",name) }
        if label.parent>=0 {
            symbols[label.parent].child_count+=1
            display=strings.trim_prefix(name,symbols[label.parent].name)
        }
        append(&symbols,Source_Outline_Symbol{name=name,display=display,kind=d.kind,source=loc,
            catalog_kind=.Procedure if label.code else .Global,parent=label.parent})
    }
    if src.partial { err="Preprocessor directives are not expanded. Some labels may be missing." }
    return
}
