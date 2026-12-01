package engine

import "core:fmt"
import "core:hash"
import "core:os"
import "core:path/filepath"
import "core:strings"
import ast "core:odin/ast"
import parser "core:odin/parser"
import tokenizer "core:odin/tokenizer"

Source_Item :: enum { Directory, File, Import, Procedure, Struct, Enum, Union, Alias, Constant, Global, ForeignImport, Declaration }

SOURCE_GRAPH_BEGIN :: "// Odviser generated procedures begin"
SOURCE_GRAPH_END :: "// Odviser generated procedures end"
graph_source_filename :: proc(g:^Graph) -> string { if g.source_file!="" { return g.source_file }; return "odviser_generated.odin" }

source_graph_parts :: proc(path:string) -> (prefix,suffix,original,err:string) {
    data,read_error:=os.read_entire_file(path,context.allocator)
    if read_error!=nil { return "","","","Cannot read the procedure's destination file." }
    original=string(data)
    start,finish:=strings.index(original,SOURCE_GRAPH_BEGIN),strings.index(original,SOURCE_GRAPH_END)
    if start<0 && finish<0 {
        prefix=original
        if !strings.has_suffix(prefix,"\n") { prefix=cat(prefix,"\n") }
        if !strings.has_suffix(prefix,"\n\n") { prefix=cat(prefix,"\n") }
        return
    }
    if start<0 || finish<start || strings.count(original,SOURCE_GRAPH_BEGIN)!=1 || strings.count(original,SOURCE_GRAPH_END)!=1 || start>0 && original[start-1]!='\n' {
        err="The destination file has damaged Odviser procedure markers."; return
    }
    end:=finish+len(SOURCE_GRAPH_END)
    if end<len(original) && original[end]=='\r' { end+=1 }; if end<len(original) && original[end]=='\n' { end+=1 }
    prefix=original[:start]; suffix=original[end:]
    return
}

source_write_error :: proc(local_root,root,path:string,p:^Project) -> string {
    if p.exploration_source!="" { return "This source project is read-only." }
    if !path_is_within(root,path) { return "Choose a destination inside the open project." }
    if err:=validate_local_output(local_root,path); err!="" { return err }
    return ""
}

source_child_path :: proc(parent,name:string) -> (path,err:string) {
    name:=strings.trim_space(name)
    if name=="" || name=="." || name==".." || strings.contains_any(name,"/\\:<>\"|?*") || strings.has_suffix(name,".") || strings.has_suffix(name," ") {
        return "","Enter a single file or directory name without path separators."
    }
    for c in name { if c<32 { return "","Names cannot contain control characters." } }
    return join_path(parent,name),""
}

parse_source_file :: proc(path,text:string) -> (file:^ast.File,err:string) {
    file=new(ast.File); file.fullpath=strings.clone(path); file.src=text
    p:=parser.default_parser()
    previous:=context.user_ptr; context.user_ptr=&err; defer { context.user_ptr=previous }
    p.err=proc(pos:tokenizer.Pos,format:string,args:..any) {
        message:=cast(^string)context.user_ptr
        if message^=="" { message^=fmt.aprintf("Line %d: %s",pos.line,fmt.aprintf(format,..args)) }
    }
    p.warn=proc(pos:tokenizer.Pos,format:string,args:..any) {}
    ok:=parser.parse_file(&p,file)
    if err!="" { return }
    if !ok || file.syntax_error_count>0 || !valid_identifier(file.pkg_name) { return file,"The file must contain a valid Odin package and declarations." }
    return file,""
}

source_package_name :: proc(directory:string) -> string {
    entries,err:=os.read_all_directory_by_path(directory,context.temp_allocator)
    if err==nil { for entry in entries {
        if entry.type!=.Regular || !strings.has_suffix(entry.name,".odin") { continue }
        data,read_error:=os.read_entire_file(entry.fullpath,context.allocator); if read_error!=nil { continue }
        if file,parse_error:=parse_source_file(entry.fullpath,string(data)); parse_error=="" { return file.pkg_name }
    } }
    name:=filepath.base(directory); if !valid_identifier(name) { name="main" }
    return name
}

create_source_container :: proc(local_root,root,parent,name,package_name:string,kind:Source_Item,p:^Project) -> (path,err:string) {
    name:=strings.trim_space(name)
    if kind!=.Directory && kind!=.File { return "","Choose a file or directory." }
    if name=="" { return "","Enter a file or directory name." }
    if kind==.File && !strings.has_suffix(name,".odin") { name=cat(name,".odin") }
    path,err=source_child_path(parent,name); if err!="" { return }
    if err=source_write_error(local_root,root,path,p); err!="" { return }
    if !os.is_directory(parent) { return path,"The destination directory no longer exists." }
    if os.exists(path) { return path,"A file or directory with that name already exists." }
    if kind==.Directory {
        if os_error:=os.make_directory(path); os_error!=nil { return path,fmt.aprintf("Cannot create directory: %v",os_error) }
    } else {
        if !valid_identifier(package_name) { return path,"Enter a valid Odin package name." }
        entries,_:=os.read_all_directory_by_path(parent,context.temp_allocator)
        for entry in entries {
            if entry.type!=.Regular || !strings.has_suffix(entry.name,".odin") { continue }
            bytes,read_error:=os.read_entire_file(entry.fullpath,context.allocator); if read_error!=nil { return path,"Cannot check the destination package." }
            if file,parse_error:=parse_source_file(entry.fullpath,string(bytes)); parse_error=="" && file.pkg_name!=package_name { return path,cat("This directory already uses package ",file.pkg_name,".") }
        }
        // Exclusive creation never replaces an existing file, including a race.
        handle,os_error:=os.open(path,os.O_WRONLY|os.O_CREATE|os.O_EXCL)
        if os_error!=nil { return path,fmt.aprintf("Cannot create file: %v",os_error) }
        defer os.close(handle)
        data:=fmt.aprintf("package %s\n",package_name)
        if _,write_error:=os.write(handle,transmute([]u8)data); write_error!=nil { return path,fmt.aprintf("Cannot write file: %v",write_error) }
    }
    return
}

// Additions preserve every existing byte and reject invalid syntax and package
// symbol collisions before writing. Graph-generated files keep their conflict
// protection; additions to their handwritten portion update the saved hash.
append_source_declaration :: proc(local_root,root,path,text,name:string,p:^Project) -> (source:Source_Location,err:string) {
    if err=source_write_error(local_root,root,path,p); err!="" { return }
    if filepath.base(path)=="odviser_generated.odin" { return source,"Use an ordinary Odin file for new declarations." }
    if strings.trim_space(text)=="" { return source,"Enter an Odin declaration." }
    if strings.contains(text,SOURCE_GRAPH_BEGIN) || strings.contains(text,SOURCE_GRAPH_END) { return source,"Procedure ownership markers cannot be added as declarations." }
    data,read_error:=os.read_entire_file(path,context.allocator)
    if read_error!=nil { return source,fmt.aprintf("Cannot read file: %v",read_error) }
    original:=string(data)
    if _,parse_error:=parse_source_file(path,original); parse_error!="" { return source,parse_error }
    if name_error:=source_name_error(root,path,name,p); name_error!="" { return source,name_error }
    relative,_:=relative_path(root,path)
    for record in p.generated { if (record.path==relative || record.path==path) && hash.fnv64a(data)!=record.content_hash { return source,"The generated file has external edits. Preserve those edits before adding declarations." } }
    prefix:=original; if !strings.has_suffix(prefix,"\n") { prefix=cat(prefix,"\n") }; if !strings.has_suffix(prefix,"\n\n") { prefix=cat(prefix,"\n") }
    content:=cat(prefix,text,"\n")
    updated,parse_error:=parse_source_file(path,content)
    if parse_error!="" { return source,cat("Invalid Odin declaration. ",parse_error) }
    added:=make(map[string]bool,context.temp_allocator)
    for decl in updated.decls {
        if decl.pos.offset<len(prefix) { continue }
        names:[dynamic]string; names.allocator=context.temp_allocator
        #partial switch n in decl.derived {
        case ^ast.Value_Decl: for expr in n.names { append(&names,name_of(expr)) }
        case ^ast.Foreign_Import_Decl: append(&names,name_of(n.name))
        }
        for declared_name in names {
            if declared_name=="" || declared_name=="_" { continue }
            if added[declared_name] { return source,"The new declarations contain a duplicate name." }; added[declared_name]=true
            if duplicate:=source_name_error(root,path,declared_name,p); duplicate!="" { return source,duplicate }
        }
    }
    aliases:=make(map[string]bool,context.temp_allocator)
    for imp in updated.imports {
        alias:=imp.name.text
        if alias=="" { import_path,_:=strconv_unquote(imp.relpath.text); alias=filepath.base(import_path); if colon:=strings.last_index(alias,":"); colon>=0 { alias=alias[colon+1:] } }
        if alias=="_" { continue }
        if aliases[alias] { return source,"An import with that alias already exists in this file." }; aliases[alias]=true
    }
    temporary:=cat(path,".tmp")
    if path_error:=validate_local_output(local_root,temporary); path_error!="" { return source,path_error }
    if os_error:=os.write_entire_file(temporary,content); os_error!=nil { return source,fmt.aprintf("Cannot add declaration: %v",os_error) }
    if os_error:=os.rename(temporary,path); os_error!=nil { return source,fmt.aprintf("Cannot replace source file: %v",os_error) }
    for &record in p.generated { if record.path==relative || record.path==path { record.content_hash=hash.fnv64a(transmute([]u8)content) } }
    source={file=strings.clone(path),line=strings.count(prefix,"\n")+1,offset=len(prefix),end_offset=len(content)}
    return
}

source_name_error :: proc(root,path,name:string,p:^Project) -> string {
    if name!="" {
        entries,list_error:=os.read_all_directory_by_path(filepath.dir(path),context.temp_allocator)
        if list_error!=nil { return "Cannot check the destination package." }
        for entry in entries {
            if entry.type!=.Regular || !strings.has_suffix(entry.name,".odin") { continue }
            bytes,read_error:=os.read_entire_file(entry.fullpath,context.allocator); if read_error!=nil { return "Cannot check an existing package file." }
            file,_:=parse_source_file(entry.fullpath,string(bytes))
            for decl in file.decls { if value,ok:=decl.derived.(^ast.Value_Decl); ok { for expr in value.names {
                if name_of(expr)==name { return "A declaration with that name already exists in this package." }
            } } else if foreign_import,ok:=decl.derived.(^ast.Foreign_Import_Decl); ok && name_of(foreign_import.name)==name { return "A foreign import with that name already exists in this package." } }
        }
        for g in p.graphs { if same_source_directory(filepath.dir(path),resolve_path(root,g.package_dir)) && g.name==name { return "A procedure with that name already exists in this package." } }
        for t in p.types { if same_source_directory(filepath.dir(path),resolve_path(root,t.package_dir)) && t.name==name { return "A type with that name already exists in this package." } }
    }
    return ""
}

same_source_directory :: proc(a,b:string) -> bool {
    left,right:=canonical_path(a),canonical_path(b)
    when ODIN_OS==.Windows { return strings.equal_fold(left,right) }
    return left==right
}
