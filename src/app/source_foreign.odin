package main

import "core:fmt"
import e "../engine"
import ui "../ui"

indexed_source_text :: proc(c:^e.Catalog,d:Source_Definition) -> (string,bool) {
    if d.language==.LD {
        if src:=e.ld_source(c,d.source.file); src!=nil { return src.text,true }
        return "",false
    }
    if d.language==.ASM {
        if src:=e.asm_source(c,d.source.file); src!=nil { return src.text,true }
        return "",false
    }
    if d.language==.C {
        src:=e.c_source(c,d.source.file)
        if src==nil || src.inconsistent { return "",false }
        return src.text,true
    }
    if file:=c.navigation.files[d.source.file]; file!=nil { return file.src,true }
    for file in c.files { if same_path(file.fullpath,d.source.file) { return file.src,true } }
    return "",false
}

source_jump_action :: proc(a:^Editor,label:string,d:Source_Definition) {
    ctx:=&a.ui
    row(ctx,26)
    if button(ctx,label) {
        a.tabs.request={kind=.Definition if .CTRL in ctx.key_down_bits else .Follow,definition=d}
    }
}

// C declarations remain available even when the implementation is assembly.
// Never give either language precedence over another possible definition.
Foreign_Sites :: struct { c:^e.C_Binding, labels:[]int }
foreign_sites :: proc(c:^e.Catalog,site:e.Source_Location) -> (sites:Foreign_Sites) {
    if c.c_index!=nil {
        if i,ok:=c.c_index.navigation.bindings[site]; ok { sites.c=&c.c_index.bindings[i] }
    }
    if c.asm_index!=nil { sites.labels=c.asm_index.bindings[site] }
    return
}

binding_destination :: proc(c:^e.Catalog,sites:Foreign_Sites) -> (Source_Definition,bool) {
    b:=sites.c
    if len(sites.labels)>0 {
        if len(sites.labels)!=1 || b!=nil && len(b.target.candidates)>0 { return {},false }
        return asm_source_definition(&c.asm_index.labels[sites.labels[0]]),true
    }
    if b!=nil {
        if b.target.status==.Resolved { return c_site_definition(c,b.target.source) }
        if b.target.status==.Declaration_Only && len(b.declarations)==1 { return c_site_definition(c,b.declarations[0]) }
    }
    return {},false
}

source_candidate_action :: proc(a:^Editor,d:Source_Definition) {
    context.allocator=context.temp_allocator
    path,ok:=e.relative_path(a.root,d.source.file)
    if !ok { path=d.source.file }
    source_jump_action(a,fmt.tprintf("%v  %s:%d",d.language,path,d.source.line),d)
}

source_binding_actions :: proc(a:^Editor,site:e.Source_Location) {
    sites:=foreign_sites(a.catalog,site)
    b:=sites.c
    ctx:=&a.ui
    d,ok:=binding_destination(a.catalog,sites)
    if ok && d.language==.ASM {
        source_jump_action(a,"Open ASM definition",d)
    } else if len(sites.labels)>0 {
        row(ctx,42); ui.text(ctx,"Multiple definitions. Choose a source location.")
        for i in sites.labels { source_candidate_action(a,asm_source_definition(&a.catalog.asm_index.labels[i])) }
        if b!=nil {
            for loc in b.target.candidates {
                if candidate,found:=c_site_definition(a.catalog,loc); found { source_candidate_action(a,candidate) }
            }
        }
    } else if b!=nil {
        if ok && b.target.status==.Resolved { source_jump_action(a,"Open C definition",d) }
        else { row(ctx,42); ui.text(ctx,b.target.reason) }
    }
    if b==nil || b.target.status!=.Resolved && b.target.status!=.Declaration_Only { return }
    for loc,i in b.declarations {
        if decl,found:=c_site_definition(a.catalog,loc); found {
            label:="Open C declaration"
            if len(b.declarations)>1 { label=fmt.tprintf("Open C declaration %d",i+1) }
            source_jump_action(a,label,decl)
        }
    }
}

source_odin_bindings :: proc(a:^Editor,keys:[]string) {
    if len(keys)==0 { return }
    c,ctx,outline:=a.catalog,&a.ui,&a.source_outline
    if len(keys)==1 {
        source_jump_action(a,"Show Odin bindings",source_entry_definition(e.unique_active_catalog_entry(c,keys[0]),c))
        return
    }
    row(ctx,26)
    if button(ctx,"Hide Odin bindings" if outline.show_bindings else "Show Odin bindings") {
        outline.show_bindings=!outline.show_bindings
    }
    if outline.show_bindings {
        for key in keys {
            if entry:=e.unique_active_catalog_entry(c,key); entry!=nil {
                ui.push_id(ctx,entry.key)
                source_jump_action(a,fmt.tprintf("%s.%s",entry.package_name,entry.name),source_entry_definition(entry,c))
                ui.pop_id(ctx)
            }
        }
    }
}

// Offer the same actions in Outline and Inspector, for both a declaration
// fragment and the selected symbol of a whole file.
source_language_actions :: proc(a:^Editor) {
    c,content,outline:=a.catalog,a.source_view_content,&a.source_outline
    if c==nil || c.c_index==nil && c.asm_index==nil && c.ld_index==nil || !content.available { return }
    if !content.whole_file {
        if entry:=selected_catalog_entry(a); entry!=nil && (entry.foreign_role==.Binding || entry.foreign_role==.Variable) {
            loc:=entry.source
            if text,ok:=indexed_source_text(c,{source=loc}); ok && content.first_offset==loc.offset &&
               loc.end_offset<=len(text) && text[loc.offset:loc.end_offset]==content.text {
                if entry.foreign_role==.Variable { ld_variable_actions(a,loc,entry.name) }
                else { source_binding_actions(a,loc) }
            }
        }
        return
    }
    if outline.selected<=0 || outline.selected>len(outline.symbols) { return }
    symbol:=&outline.symbols[outline.selected-1]
    if src:=e.ld_source(c,content.file); src!=nil {
        if src.text!=content.text || outline.selected>len(src.symbols) { return }
        s:=&c.ld_index.symbols[src.symbols[outline.selected-1]]
        if s.source==symbol.source { ld_symbol_actions(a,s) }
    } else if src:=e.asm_source(c,content.file); src!=nil {
        if src.text!=content.text || outline.selected>len(src.labels) { return }
        label:=&c.asm_index.labels[src.labels[outline.selected-1]]
        if label.source==symbol.source { source_odin_bindings(a,label.bindings[:]) }
    } else if src:=e.c_source(c,content.file); src!=nil {
        if src.inconsistent || src.text!=content.text { return }
        rows:=c.c_index.navigation.by_site[symbol.source]
        keys:=make([]string,len(rows),context.temp_allocator)
        for j,i in rows { keys[i]=c.c_index.bindings[j].key }
        source_odin_bindings(a,keys)
    } else if symbol.catalog_kind==.Global && c.ld_index!=nil {
        if text,ok:=indexed_source_text(c,{source=symbol.source}); !ok || text!=content.text { return }
        ld_variable_actions(a,symbol.source,symbol.name)
    } else if symbol.catalog_kind==.Foreign {
        if text,ok:=indexed_source_text(c,{source=symbol.source}); !ok || text!=content.text { return }
        source_binding_actions(a,symbol.source)
    }
}
