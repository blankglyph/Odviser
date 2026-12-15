package engine

import "core:slice"

ld_target_location :: proc(c:^Catalog,target:LD_Target) -> Source_Location {
    switch target.language {
    case .LD: return c.ld_index.symbols[target.index].source
    case .Odin: return c.entries[target.index].source
    case .ASM: return c.asm_index.labels[target.index].source
    }
    unreachable()
}

// Without a link command we cannot pick one of several executables that
// use the same script. Preserve each eligible entry point for the sidebar.
resolve_ld_sources :: proc(c:^Catalog,job:^Job) {
    index:=c.ld_index
    entries:map[string][dynamic]LD_Target
    for s in index.symbols { if s.kind==.Entry { entries[s.name]=nil } }
    if c.asm_index!=nil {
        for label,i in c.asm_index.labels {
            if !label.code || !label.exported || label.name not_in entries { continue }
            group:=entries[label.name]; append(&group,LD_Target{.ASM,i}); entries[label.name]=group
        }
    }
    for &entry,i in c.entries {
        if i%1024==0 && is_stopping(job) { return }
        if !entry.active || entry.conditional || entry.foreign_role!=.Variable && entry.foreign_role!=.Export { continue }
        if unique_active_catalog_entry(c,entry.key)!=&entry { continue }
        name,_:=foreign_effective_link(c,&entry)
        if name=="" { continue }
        if entry.foreign_role==.Variable {
            defs:=index.definitions[name]
            if len(defs)==0 { continue }
            index.bindings[{entry.source,entry.name}]=defs[:]
            if len(defs)==1 { append(&index.symbols[defs[0]].bindings,entry.key) }
        } else if name in entries && ensure_entry_syntax(c,&entry) && entry.body!=nil {
            group:=entries[name]; append(&group,LD_Target{.Odin,i}); entries[name]=group
        }
    }
    for &s,i in index.symbols {
        if s.kind!=.Entry { continue }
        append(&s.candidates,..entries[s.name][:])
        for id in index.definitions[s.name] {
            if index.symbols[id].source.file==s.source.file { append(&s.candidates,LD_Target{.LD,id}) }
        }
        if len(s.candidates)==0 { continue }
        src:=index.files[s.source.file]
        target:=s.candidates[0]
        if len(s.candidates)>1 {
            slice.sort_by_with_data(s.candidates[:],proc(a,b:LD_Target,data:rawptr) -> bool {
                c:=(^Catalog)(data)
                x,y:=ld_target_location(c,a),ld_target_location(c,b)
                return x.offset<y.offset if x.file==y.file else x.file<y.file
            },c)
            // Select ENTRY itself so the user can choose a destination.
            target={.LD,i}
        }
        src.links[s.source.offset]=target
        src.links[s.directive]=target
    }
}
