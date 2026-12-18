package main

import "core:fmt"
import "core:mem"
import "core:path/filepath"
import "core:strings"
import e "../engine"

c_index_warning :: proc(index:^e.C_Index) -> string {
    for d in index.diagnostics {
        if d.warning { continue }
        if d.source.line>0 {
            return fmt.tprintf("C index incomplete. %s:%d\n%s",filepath.base(d.source.file),d.source.line,d.message)
        }
        return fmt.tprintf("C index incomplete. %s",d.message)
    }
    return "C index incomplete."
}

c_source_definition :: proc(f:^e.C_Function) -> Source_Definition {
    return {language=.C,key=f.key,name=f.name,kind="C function" if f.definition else "C declaration",
        detail=f.signature,source=f.identifier}
}

c_site_definition :: proc(c:^e.Catalog,site:e.Source_Location) -> (Source_Definition,bool) {
    if i,ok:=c.c_index.navigation.sites[site]; ok { return c_source_definition(&c.c_index.functions[i]),true }
    return {},false
}

c_symbol_destination :: proc(c:^e.Catalog,symbol:string) -> Source_Definition {
    idx:=c.c_index
    target:=idx.navigation.targets[symbol]
    if target.status==.Declaration_Only && len(target.candidates)==1 {
        d,_:=c_site_definition(c,target.candidates[0]); return d
    }
    if target.status!=.Resolved { return {} }
    if d,ok:=c_site_definition(c,target.source); ok { return d }
    return source_entry_definition(e.unique_active_catalog_entry(c,target.key),c)
}

// A header can be visited in several translation units. Follow a token only
// when all observations agree on its physical destination. Macro expansions
// without a matching identifier at the reported offset stay inert.
build_c_source_links :: proc(c:^e.Catalog,src:^e.C_Source,targets:^map[int]Source_Definition) {
    context.allocator=context.temp_allocator
    idx:=c.c_index
    conflicts:map[int]bool
    for i in src.references {
        ref:=&idx.references[i]
        at,end:=ref.source.offset,ref.source.end_offset
        if conflicts[at] || at<0 || end>len(src.text) || at>=end || src.text[at:end]!=ref.name { continue }
        d:=c_symbol_destination(c,ref.symbol)
        if previous,seen:=targets^[at]; d.source.file=="" || seen && previous.source!=d.source {
            conflicts[at]=true; delete_key(targets,at); continue
        }
        targets^[at]=d
    }
    for i in src.functions {
        f:=&idx.functions[i]
        at:=f.identifier.offset
        if !f.definition {
            if d:=c_symbol_destination(c,f.symbol); d.source.file!="" && d.source!=f.identifier {
                targets^[at]=d; continue
            }
        }
        // Multiple aliases are offered by name in the sidebar.
        if rows:=idx.navigation.by_site[f.identifier]; len(rows)==1 {
            entry:=e.unique_active_catalog_entry(c,idx.bindings[rows[0]].key)
            if entry!=nil { targets^[at]=source_entry_definition(entry,c) }
        }
    }
}

c_outline_symbols :: proc(c:^e.Catalog,src:^e.C_Source,text:string,allocator:mem.Allocator) -> (symbols:[dynamic]Source_Outline_Symbol,err:string) {
    if src==nil || src.inconsistent || src.text!=text { return nil,"Refresh the index to show C symbols for this file." }
    context.allocator=allocator
    for i in src.functions {
        f:=&c.c_index.functions[i]
        d:=c_source_definition(f)
        loc:=d.source; loc.file=strings.clone(loc.file)
        append(&symbols,Source_Outline_Symbol{name=strings.clone(d.name),detail=strings.clone(d.detail),
            source=loc,kind=d.kind,catalog_kind=.Procedure,parent= -1})
    }
    return
}
