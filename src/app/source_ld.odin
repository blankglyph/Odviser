package main

import "core:fmt"
import "core:mem"
import "core:strings"
import e "../engine"
import ui "../ui"

ld_catalog_kind :: proc(kind:e.LD_Kind) -> e.Catalog_Kind {
    switch kind {
    case .Entry: return .Procedure
    case .Section: return .Type
    case .Assignment: return .Global
    case .Header,.Region: return .Constant
    }
    unreachable()
}

ld_source_definition :: proc(symbol:^e.LD_Symbol) -> Source_Definition {
    kinds:=[e.LD_Kind]string{.Entry="Entry point",.Section="Output section",.Assignment="Linker symbol",
                             .Header="Program header",.Region="Memory region"}
    return {language=.LD,key=symbol.key,name=symbol.name,kind=kinds[symbol.kind],detail=symbol.detail,source=symbol.source}
}

ld_target_definition :: proc(c:^e.Catalog,target:e.LD_Target) -> Source_Definition {
    switch target.language {
    case .LD: return ld_source_definition(&c.ld_index.symbols[target.index])
    case .Odin: return source_entry_definition(&c.entries[target.index],c)
    case .ASM: return asm_source_definition(&c.asm_index.labels[target.index])
    }
    unreachable()
}

build_ld_source_links :: proc(c:^e.Catalog,src:^e.LD_Source,targets:^map[int]Source_Definition) {
    for at,target in src.links {
        d:=ld_target_definition(c,target)
        if target.language==.LD && c.ld_index.symbols[target.index].kind==.Entry {
            d.detail="Choose a matching definition in the sidebar."
        }
        targets^[at]=d
    }
    for i in src.symbols {
        s:=&c.ld_index.symbols[i]
        if len(s.bindings)==1 {
            targets^[s.source.offset]=source_entry_definition(e.unique_active_catalog_entry(c,s.bindings[0]),c)
        }
    }
}

ld_highlight_lines :: proc(src:^e.LD_Source,text:string,allocator:mem.Allocator) -> ([]string,[][]Source_Highlight_Span) {
    if src==nil || src.text!=text { return source_token_lines(text,nil,allocator) }
    tokens:=make([]Source_Highlight_Token,len(src.tokens),context.temp_allocator)
    defer delete(tokens)
    for raw,i in src.tokens {
        item:=&tokens[i]
        item.token.pos.offset=raw.start; item.end=raw.start+len(raw.text)
        switch raw.kind {
        case .Name:
            item.token.kind=.Ident
            if raw.text[0]=='.' { item.kind=.Type }
        case .Keyword:
            item.kind=.Keyword
            if raw.text=="ENTRY" { item.token.kind=.Ident }
        case .Entry: item.token.kind=.Ident; item.kind=.Procedure
        case .Section: item.token.kind=.Ident; item.kind=.Type
        case .Definition: item.token.kind=.Ident; item.kind=.Constant
        case .Number: item.kind=.Number
        case .String: item.kind=.String
        case .Comment: item.kind=.Comment
        case .Punctuation: item.kind=.Punctuation
        }
    }
    return source_token_lines(text,tokens,allocator)
}

ld_outline_symbols :: proc(c:^e.Catalog,src:^e.LD_Source,text:string,allocator:mem.Allocator) -> (symbols:[dynamic]Source_Outline_Symbol,err:string) {
    if src==nil || src.text!=text { return nil,"Refresh the index to show linker symbols for this file." }
    context.allocator=allocator
    path:=strings.clone(src.path)
    for i in src.symbols {
        s:=&c.ld_index.symbols[i]
        d:=ld_source_definition(s)
        loc:=s.source; loc.file=path
        name:=strings.clone(s.name)
        label:=name
        #partial switch s.kind {
        case .Entry: label=fmt.aprintf("ENTRY(%s)",s.name)
        case .Header: label=fmt.aprintf("PHDR  %s",s.name)
        case .Region: label=fmt.aprintf("MEMORY  %s",s.name)
        }
        append(&symbols,Source_Outline_Symbol{name=name,display=label,kind=d.kind,
            source=loc,detail=strings.clone(s.detail),catalog_kind=ld_catalog_kind(s.kind),parent=s.parent})
        if s.parent>=0 { symbols[s.parent].child_count+=1 }
    }
    if src.partial { err="Partial outline. Check unmatched delimiters or unexpanded includes." }
    return
}

ld_symbol_actions :: proc(a:^Editor,s:^e.LD_Symbol) {
    if s.kind!=.Entry {
        source_odin_bindings(a,s.bindings[:])
        return
    }
    ctx:=&a.ui
    switch len(s.candidates) {
    case 0:
        row(ctx,42); ui.text(ctx,"No matching entry point in the index.")
    case 1:
        source_jump_action(a,"Open entry point",ld_target_definition(a.catalog,s.candidates[0]))
    case:
        row(ctx,26); ui.label(ctx,fmt.tprintf("%d entry points for %s",len(s.candidates),s.name))
        scroll:=len(s.candidates)>8
        if scroll { row(ctx,220); ui.begin_panel(ctx,"Linker entry points") }
        for candidate in s.candidates { source_candidate_action(a,ld_target_definition(a.catalog,candidate)) }
        if scroll { ui.end_panel(ctx) }
    }
}

ld_variable_actions :: proc(a:^Editor,site:e.Source_Location,name:string) {
    if a.catalog.ld_index==nil { return }
    defs:=a.catalog.ld_index.bindings[{site,name}]
    if len(defs)==1 {
        source_jump_action(a,"Open linker symbol",ld_source_definition(&a.catalog.ld_index.symbols[defs[0]]))
    } else if len(defs)>1 {
        row(&a.ui,42); ui.text(&a.ui,"Multiple linker definitions. Choose a script.")
        for i in defs { source_candidate_action(a,ld_source_definition(&a.catalog.ld_index.symbols[i])) }
    }
}
