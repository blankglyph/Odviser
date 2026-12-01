package engine

import "core:hash"
import "core:os"
import "core:path/filepath"

save_type_source :: proc(local_root,root,path,original,updated:string,p:^Project) -> string {
    return save_declaration_source(local_root,root,path,original,updated,p,"type")
}

save_declaration_source :: proc(local_root,root,path,original,updated:string,p:^Project,kind:string) -> string {
    if err:=source_write_error(local_root,root,path,p); err!="" { return err }
    current,read_error:=os.read_entire_file(path,context.temp_allocator)
    if read_error!=nil { return cat("Cannot read the ",kind,"'s source file.") }
    if string(current)!=original { return cat("The source file changed. Refresh before applying this ",kind," edit.") }
    if _,err:=parse_source_file(path,updated); err!="" { return err }
    relative,_:=relative_path(root,path)
    for record in p.generated { if (record.path==relative || record.path==path) && record.content_hash!=hash.fnv64a(current) { return cat("The generated file has external edits. Preserve them before editing this ",kind,".") } }
    temporary:=cat(path,".odviser-",kind,".tmp")
    if err:=validate_local_output(local_root,temporary); err!="" { return err }
    if os.exists(temporary) { return cat("A previous ",kind,"-edit temporary file exists. Preserve or remove it before retrying.") }
    if err:=os.write_entire_file(temporary,updated); err!=nil { return cat("Cannot write the ",kind," edit.") }
    if err:=os.rename(temporary,path); err!=nil { _=os.remove(temporary); return cat("Cannot replace the ",kind,"'s source file.") }
    for &record in p.generated { if record.path==relative || record.path==path { record.content_hash=hash.fnv64a(transmute([]u8)updated) } }
    return ""
}

type_name_collision :: proc(c:^Catalog,entry:^Catalog_Entry,name:string) -> bool {
    if c==nil || entry==nil || entry.name==name { return false }
    for &candidate in c.entries {
        if candidate.package_path==entry.package_path && candidate.name==name && candidate.source!=entry.source { return true }
    }
    return false
}

project_type_for_entry :: proc(p:^Project,root:string,entry:^Catalog_Entry) -> ^Type_Declaration {
    if entry==nil || filepath.base(entry.source.file)!="odviser_generated.odin" { return nil }
    for &declaration in p.types {
        if declaration.name==entry.name && same_source_directory(resolve_path(root,declaration.package_dir),entry.package_path) { return &declaration }
    }
    return nil
}
