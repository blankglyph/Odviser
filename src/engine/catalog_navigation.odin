package engine

import ast "core:odin/ast"
import "core:strings"

Catalog_Name :: struct { scope,name:string }
Catalog_File_Name :: struct { file:^ast.File, name:string }
Catalog_Import_Site :: struct { file:string, offset:int }
Catalog_Call_Site :: struct { caller,file:string, offset:int }
Catalog_Import_Targets :: struct { active,all:^Catalog_Entry }

// These lookups borrow the completed catalog. Attaching syntax changes AST
// fields in place, so the declaration and file identities remain valid.
Catalog_Navigation :: struct {
    active:map[string]^Catalog_Entry,
    types:map[Catalog_Name]bool,
    body_imports:map[Catalog_File_Name]string,
    calls:map[Catalog_Call_Site]string,
    files:map[string]^ast.File,
    file_entries:map[^ast.File][dynamic]^Catalog_Entry,
    packages:map[^ast.File]string,
    names,inactive_names:map[Catalog_Name]^Catalog_Entry,
    source_imports:map[Catalog_File_Name]Catalog_Import_Targets,
    source_import_sites:map[Source_Location]Catalog_Import_Targets,
}

catalog_navigation :: proc(c:^Catalog) -> Catalog_Navigation {
    n:=Catalog_Navigation{active=make(map[string]^Catalog_Entry,len(c.entries)),names=make(map[Catalog_Name]^Catalog_Entry,len(c.entries))}
    package_keys:map[string]Catalog_Import_Targets
    for file in c.files { if file.fullpath not_in n.files { n.files[file.fullpath]=file } }
    for &entry in c.entries {
        n.packages[entry.file]=entry.package_path
        if entry.file!=nil {
            entries:=n.file_entries[entry.file]
            append(&entries,&entry)
            n.file_entries[entry.file]=entries
        }
        if entry.active && !entry.conditional {
            _,duplicate:=n.active[entry.key]
            n.active[entry.key]=nil if duplicate else &entry
        }
        name:=Catalog_Name{entry.package_path,entry.name}
        #partial switch entry.kind {
        case .Package:
            targets:=package_keys[entry.key]
            targets.all=&entry
            if entry.active { targets.active=&entry }
            package_keys[entry.key]=targets
            continue
        case .Import: continue
        case .Type: n.types[name]=true
        case:
        }
        names:=&n.names if entry.active else &n.inactive_names
        _,duplicate:=names^[name]
        names^[name]=nil if duplicate else &entry
    }
    body_import_keys:map[Catalog_Import_Site]string
    for rel in c.relations {
        switch rel.kind {
        case .Import:
            site:=Catalog_Import_Site{rel.source.file,rel.source.offset}
            if site not_in body_import_keys && strings.has_suffix(rel.to_key,"::package") {
                body_import_keys[site]=rel.to_key[:len(rel.to_key)-len("::package")]
            }
            if !rel.unresolved { n.source_import_sites[rel.source]=package_keys[rel.to_key] }
        case .Call:
            if !rel.unresolved && !rel.conditional {
                site:=Catalog_Call_Site{rel.from_key,rel.source.file,rel.source.offset}
                if site not_in n.calls { n.calls[site]=rel.to_key }
            }
        case .Type,.Data:
        }
    }
    for &entry in c.entries {
        if entry.kind!=.Import || entry.file==nil { continue }
        name:=Catalog_File_Name{entry.file,entry.name}
        if name not_in n.body_imports {
            if path,ok:=body_import_keys[{entry.source.file,entry.source.offset}]; ok { n.body_imports[name]=path }
        }
        n.source_imports[name]=n.source_import_sites[entry.source]
    }
    delete(package_keys); delete(body_import_keys)
    return n
}
