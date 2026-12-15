package main

import "core:fmt"
import "core:mem"
import "core:strings"
import e "../engine"
import ui "../ui"

indexed_source_text :: proc(c:^e.Catalog,d:Source_Definition) -> (string,bool) {
    if d.language==.C {
        src:=e.c_source(c,d.source.file)
        if src==nil || src.inconsistent { return "",false }
        return src.text,true
    }
    if file:=c.navigation.files[d.source.file]; file!=nil { return file.src,true }
    for file in c.files { if same_path(file.fullpath,d.source.file) { return file.src,true } }
    return "",false
}

source_c_binding :: proc(c:^e.Catalog,entry:^e.Catalog_Entry) -> ^e.C_Binding {
    if c==nil || c.c_index==nil || entry==nil || entry.foreign_role!=.Binding { return nil }
    if i,ok:=c.c_index.navigation.bindings[entry.source]; ok { return &c.c_index.bindings[i] }
    return nil
}

c_source_definition :: proc(f:^e.C_Function) -> Source_Definition {
    return {language=.C,key=f.key,name=f.name,kind="C function" if f.definition else "C declaration",
        detail=f.signature,source=f.identifier}
}

c_site_definition :: proc(c:^e.Catalog,site:e.Source_Location) -> (Source_Definition,bool) {
    if i,ok:=c.c_index.navigation.sites[site]; ok { return c_source_definition(&c.c_index.functions[i]),true }
    return {},false
}

binding_destination :: proc(c:^e.Catalog,b:^e.C_Binding) -> (Source_Definition,bool) {
    if b.target.status==.Resolved { return c_site_definition(c,b.target.source) }
    if b.target.status==.Declaration_Only && len(b.declarations)==1 { return c_site_definition(c,b.declarations[0]) }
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

source_jump_action :: proc(a:^Editor,label:string,d:Source_Definition) {
    ctx:=&a.ui
    row(ctx,26)
    if button(ctx,label) {
        a.tabs.request={kind=.Definition if .CTRL in ctx.key_down_bits else .Follow,definition=d}
    }
}

source_binding_actions :: proc(a:^Editor,b:^e.C_Binding) {
    if b==nil { return }
    ctx:=&a.ui
    if b.target.status==.Resolved {
        if d,ok:=binding_destination(a.catalog,b); ok { source_jump_action(a,"Open C definition",d) }
    } else {
        row(ctx,42); ui.text(ctx,b.target.reason)
    }
    if b.target.status!=.Resolved && b.target.status!=.Declaration_Only { return }
    for site,i in b.declarations {
        if d,ok:=c_site_definition(a.catalog,site); ok {
            label:="Open C declaration"
            if len(b.declarations)>1 { label=fmt.tprintf("Open C declaration %d",i+1) }
            source_jump_action(a,label,d)
        }
    }
}

// Offer the same actions in Outline and Inspector. A file opened from a
// call selects its symbol automatically. File browsing uses the outline row.
source_language_actions :: proc(a:^Editor) {
    c,content,outline:=a.catalog,a.source_view_content,&a.source_outline
    if c==nil || c.c_index==nil || !content.available { return }
    if !content.whole_file {
        if b:=source_c_binding(c,selected_catalog_entry(a)); b!=nil {
            if text,ok:=indexed_source_text(c,{source=b.source}); ok && content.first_offset==b.source.offset &&
               b.source.end_offset<=len(text) && text[b.source.offset:b.source.end_offset]==content.text {
                source_binding_actions(a,b)
            }
        }
        return
    }
    if outline.selected<=0 || outline.selected>len(outline.symbols) { return }
    symbol:=&outline.symbols[outline.selected-1]
    if src:=e.c_source(c,content.file); src!=nil {
        if src.inconsistent || src.text!=content.text { return }
        rows:=c.c_index.navigation.by_site[symbol.source]
        if len(rows)==0 { return }
        ctx:=&a.ui
        if len(rows)==1 {
            b:=&c.c_index.bindings[rows[0]]
            source_jump_action(a,"Show Odin bindings",source_entry_definition(e.unique_active_catalog_entry(c,b.key),c))
            return
        }
        row(ctx,26)
        if button(ctx,"Hide Odin bindings" if outline.show_bindings else "Show Odin bindings") {
            outline.show_bindings=!outline.show_bindings
        }
        if outline.show_bindings {
            for j in rows {
                b:=&c.c_index.bindings[j]
                if entry:=e.unique_active_catalog_entry(c,b.key); entry!=nil {
                    ui.push_id(ctx,entry.key)
                    source_jump_action(a,fmt.tprintf("%s.%s",entry.package_name,entry.name),source_entry_definition(entry,c))
                    ui.pop_id(ctx)
                }
            }
        }
    } else if symbol.catalog_kind==.Foreign {
        if text,ok:=indexed_source_text(c,{source=symbol.source}); !ok || text!=content.text { return }
        if i,ok:=c.c_index.navigation.bindings[symbol.source]; ok { source_binding_actions(a,&c.c_index.bindings[i]) }
    }
}
