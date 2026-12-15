package engine

// Only explicit exports cross a file boundary. Resolve references after
// scanning all files, including global directives below their labels.
resolve_asm_sources :: proc(c:^Catalog,scans:[]Asm_Scan,job:^Job) {
    index:=c.asm_index
    globals:map[string][dynamic]int
    for &s in scans {
        for i in s.src.labels {
            label:=&index.labels[i]
            if label.parent>=0 || !s.globals[label.name] || s.uncertain[label.name] { continue }
            label.exported=true
            group:=globals[label.name]; append(&group,i); globals[label.name]=group
        }
    }
    // Count competing exports even when their body or configuration is
    // uncertain. An extern should never select the first one in file order.
    exports:map[string]^Catalog_Entry
    for &entry in c.entries {
        if !entry.active || entry.foreign_role!=.Binding && entry.foreign_role!=.Export { continue }
        symbol,_:=foreign_effective_link(c,&entry)
        if symbol=="" { continue }
        unique:=!entry.conditional && unique_active_catalog_entry(c,entry.key)==&entry
        if entry.foreign_role==.Export {
            if symbol in exports || !unique || !ensure_entry_syntax(c,&entry) || entry.body==nil {
                exports[symbol]=nil
            } else { exports[symbol]=&entry }
            continue
        }
        if !unique { continue }
        sites:=globals[symbol]
        if len(sites)==0 { continue }
        for i in sites { if !index.labels[i].code { unique=false; break } }
        if !unique { continue }
        index.bindings[entry.source]=sites[:]
        if len(sites)==1 {
            label:=&index.labels[sites[0]]
            append(&label.bindings,entry.key)
        }
    }
    for &s in scans {
        if is_stopping(job) { return }
        for ref in s.refs {
            if s.uncertain[ref.name] { continue }
            if i,exists:=s.sites[ref.name]; exists {
                if i>0 { s.src.links[ref.offset]={label=&index.labels[i-1]} }
                continue
            }
            if !s.externs[ref.name] { continue }
            sites:=globals[ref.name]
            if c.ld_index!=nil && ref.name in c.ld_index.definitions {
                defs:=c.ld_index.definitions[ref.name]
                if len(defs)==1 && len(sites)==0 && ref.name not_in exports {
                    s.src.links[ref.offset]={linker_symbol=&c.ld_index.symbols[defs[0]]}
                }
                continue
            }
            if entry,exists:=exports[ref.name]; exists {
                if entry!=nil && len(sites)==0 { s.src.links[ref.offset]={odin_key=entry.key} }
            } else if len(sites)==1 { s.src.links[ref.offset]={label=&index.labels[sites[0]]} }
        }
    }
}
