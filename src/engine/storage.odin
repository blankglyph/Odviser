package engine

import "base:runtime"
import "core:os"
import "core:fmt"
import "core:hash"
import "core:strings"
import "core:path/filepath"
import "core:encoding/json"

join_path :: proc(parts:..string) -> string { path,_:=filepath.join(parts); return path }
resolve_path :: proc(root,path:string) -> string { if os.is_absolute_path(path) { return absolute_path(path) }; return absolute_path(join_path(root,path)) }
metadata_dir :: proc(root:string) -> string { return join_path(root,".odviser") }
project_path :: proc(root:string) -> string { return join_path(metadata_dir(root),"project.json") }
same_path :: proc(a,b:string) -> bool {
    left,right:=canonical_path(a),canonical_path(b)
    when ODIN_OS==.Windows { return strings.equal_fold(left,right) }
    return left==right
}
path_is_within :: proc(root,path:string) -> bool {
    a,b:=canonical_path(root),canonical_path(path)
    when ODIN_OS==.Windows { a=strings.to_lower(a,context.temp_allocator); b=strings.to_lower(b,context.temp_allocator) }
    return a==b || strings.has_prefix(b,cat(strings.trim_right(a,"/"),"/"))
}
is_bundled_source :: proc(local_root, path: string) -> bool {
    return path_is_within(join_path(local_root, "examples"), path) ||
           path_is_within(join_path(local_root, "demos"), path)
}
validate_plain_path :: proc(path:string) -> string {
    current:=absolute_path(path)
    for {
        info,err:=os.lstat(current,context.temp_allocator)
        if err==nil && info.type==.Symlink { return "Workspace and source paths cannot use symbolic links or junctions" }
        if err!=nil && os.exists(current) { return "Cannot verify workspace path" }
        parent:=filepath.dir(current); if parent==current { break }; current=parent
    }
    return ""
}
validate_local_output :: proc(local_root,path:string) -> string {
    if !path_is_within(local_root,path) { return "Saved files must stay inside Odviser" }
    if is_bundled_source(local_root, path) { return "Bundled examples and demos are read-only" }
    return validate_plain_path(path)
}
validate_exploration_workspace :: proc(local_root,source_root,workspace_root:string) -> string {
    if err:=validate_plain_path(source_root); err!="" { return err }
    if is_bundled_source(local_root, workspace_root) {
        return "Choose a detached workspace under Odviser/build for bundled examples and demos"
    }
    if !same_path(source_root,workspace_root) {
        if !path_is_within(join_path(local_root,"build"),workspace_root) { return "Choose a detached workspace under Odviser/build" }
        if path_is_within(source_root,workspace_root) || path_is_within(workspace_root,source_root) { return "A detached workspace must be separate from the source tree" }
    }
    return validate_plain_path(metadata_dir(workspace_root))
}
// Keep an existing authored project document available for authoring when
// the same folder is opened for exploration.
exploration_project_path :: proc(source,workspace:string) -> string {
    primary:=project_path(workspace)
    if !same_path(source,workspace) { return primary }
    sidecar:=join_path(metadata_dir(workspace),"layout.json")
    if os.exists(sidecar) { return sidecar }
    if os.exists(primary) && validate_plain_path(primary)=="" {
        context.allocator=context.temp_allocator
        data,err:=os.read_entire_file(primary,runtime.heap_allocator())
        defer delete(data,runtime.heap_allocator())
        if err==nil {
            owner,found:=metadata_string_field(data,"exploration_source")
            if found && owner=="" { return sidecar }
            // Older authored documents may omit the optional owner field.
            if !found { existing,load_err:=load_project(workspace); if load_err=="" && existing.exploration_source=="" { return sidecar } }
        }
    }
    return primary
}
// The writer puts ownership fields before the potentially large graph or catalog.
metadata_string_field :: proc(data:[]u8,field:string) -> (string,bool) {
    parser:=json.make_parser(data)
    if !json.allow_token(&parser,.Open_Brace) { return "",false }
    for parser.curr_token.kind==.String {
        key,err:=json.parse_object_key(&parser,context.temp_allocator)
        if err!=nil || json.parse_colon(&parser)!=nil { return "",false }
        value,value_err:=json.parse_value(&parser)
        if value_err!=nil { return "",false }
        if key==field { s,ok:=value.(json.String); return string(s),ok }
        if !json.allow_token(&parser,.Comma) { break }
    }
    return "",false
}
// Version recorded in saved exploration layouts and project history.
SOURCE_LOCATION_VERSION :: 3
save_exploration_project :: proc(local_root,source_root,workspace_root:string,p:^Project) -> string {
    if err:=validate_exploration_workspace(local_root,source_root,workspace_root); err!="" { return err }
    p.exploration_source=strings.clone(absolute_path(source_root))
    p.exploration_source_version=SOURCE_LOCATION_VERSION
    path:=exploration_project_path(source_root,workspace_root)
    saved:=p^
    if same_path(source_root,workspace_root) { saved.exploration_source="." }
    return write_project_file(path,&saved)
}
resolved_config :: proc(root:string,c:Config) -> Config {
    data,_:=json.marshal(c); result:Config; _=json.unmarshal(data,&result)
    for &path in result.exclusions.paths {
        if path!="" { path=canonical_path(resolve_path(root,path)) }
    }
    for &collection in result.collections { collection.path=resolve_path(root,collection.path) }
    for &path in result.library_roots { path=resolve_path(root,path) }
    for &path in result.loaded_packages { path=resolve_path(root,path) }
    if result.odin_root!="" { result.odin_root=resolve_path(root,result.odin_root) }
    if strings.contains_any(result.compiler,"/\\") { result.compiler=resolve_path(root,result.compiler) }
    return result
}
save_project :: proc(root:string,p:^Project) -> string {
    if p.exploration_source!="" && path_is_within(resolve_path(root,p.exploration_source),root) { return "Use the exploration workspace to save exploration metadata" }
    return write_project_file(project_path(root),p)
}
write_project_file :: proc(path:string,p:^Project) -> string {
    if p.version!=FORMAT_VERSION { return "Unsupported project version" }
    data,e:=marshal_project(p); if e!=nil { return fmt.aprintf("Cannot encode project: %v",e) }
    return write_metadata_file(path,data)
}
// Publish only complete files, including when two editor instances save.
write_metadata_file :: proc(path:string,data:[]u8,replace_existing:=true) -> string {
    if err:=validate_plain_path(path); err!="" { return err }
    dir:=filepath.dir(path)
    if err:=os.make_directory_all(dir); err!=nil && err!=.Exist { return fmt.aprintf("Cannot create %s: %v",dir,err) }
    file,err:=os.create_temp_file(dir,".odviser-*.tmp"); if err!=nil { return fmt.aprintf("Cannot create a temporary file in %s: %v",dir,err) }
    tmp:=strings.clone(os.name(file),context.temp_allocator)
    written,write_err:=os.write(file,data)
    os.close(file)
    defer os.remove(tmp)
    if write_err!=nil || written!=len(data) { return fmt.aprintf("Cannot finish writing %s",path) }
    if !replace_existing {
        return publish_missing_metadata(tmp,path)
    } else if rename_err:=os.rename(tmp,path); rename_err!=nil { return fmt.aprintf("Cannot replace %s: %v",path,rename_err) }
    return ""
}
load_project :: proc(root:string) -> (p:Project,err:string) {
    return load_project_file(project_path(root))
}
load_project_file :: proc(path:string) -> (p:Project,err:string) {
    data,e:=os.read_entire_file(path,runtime.heap_allocator()); if e!=nil { return new_project(),fmt.aprintf("Cannot read project: %v",e) }
    defer delete(data,runtime.heap_allocator())
    if j:=json.unmarshal(data,&p); j!=nil { return p,fmt.aprintf("Invalid project JSON: %v",j) }
    restore_literal_bytes(&p)
    if !normalize_project(&p) { return p,"Unsupported project version; source and project were left intact" }; return
}
write_generated :: proc(root:string,p:^Project,files:[]Generated_File,local_root:="") -> string {
    if p.exploration_source!="" { return "Generation is disabled for read-only exploration workspaces" }
    if local_root != "" {
        if err := validate_local_output(local_root, project_path(root)); err != "" { return err }
    }
    // Preflight every output before writing any file.
    for file in files {
        relative,inside:=relative_path(root,file.path); if !inside || relative==".." || strings.has_prefix(relative,"../") { return "Generated output must stay inside the project directory" }
        for path in ([]string{file.path,cat(file.path,".tmp"),cat(file.path,".map.json")}) {
            err := validate_local_output(local_root, path) if local_root != "" else validate_plain_path(path)
            if err != "" { return err }
        }
        if os.exists(file.path) {
            data,e:=os.read_entire_file(file.path,context.allocator); if e!=nil { return "Cannot read existing generated file" }
            known,tracked:=false,false; for record in p.generated { if record.path==file.path || record.path==relative { tracked=true; known=hash.fnv64a(data)==record.content_hash; break } }
            if file.source_merge && !tracked && !strings.contains(string(data),SOURCE_GRAPH_BEGIN) && string(data)==file.original_content { known=true }
            if !known { return cat("Generated file conflict: ",file.path,". Preserve or move the edited file before regenerating.") }
        } else if file.source_merge { return "The procedure's destination file no longer exists" }
    }
    for file in files {
        dir:=filepath.dir(file.path); err:=os.make_directory_all(dir); if err!=nil && !os.is_directory(dir) { return fmt.aprintf("Cannot create output directory: %v",err) }
        if e:=os.write_entire_file(cat(file.path,".tmp"),file.content); e!=nil { return fmt.aprintf("Cannot write output: %v",e) }
        if e:=os.rename(cat(file.path,".tmp"),file.path); e!=nil { return fmt.aprintf("Cannot replace output: %v",e) }
        relative,_:=relative_path(root,file.path)
        found:=false; for &record in p.generated { if record.path==file.path || record.path==relative { record.path=relative; record.content_hash=hash.fnv64a(transmute([]u8)file.content); found=true; break } }
        if !found { append(&p.generated,Generated_Record{relative,hash.fnv64a(transmute([]u8)file.content)}) }
        mappings,_:=json.marshal(file.mappings[:],{pretty=true}); _=os.write_entire_file(cat(file.path,".map.json"),mappings)
    }; return save_project(root,p)
}
parse_parameters :: proc(p:^Project,text:string) -> ([dynamic]Parameter,string) {
    result:[dynamic]Parameter
    if strings.trim_space(text)=="" { return result,"" }
    for item in strings.split(text,",",context.temp_allocator) {
        parts:=strings.split(strings.trim_space(item),":",context.temp_allocator)
        if len(parts)!=2 { return result,"Use name:type, name:type" }
        name,t:=strings.trim_space(parts[0]),strings.trim_space(parts[1])
        if !valid_identifier(name) || !safe_type(t) { return result,"Invalid parameter name or type" }
        for param in result { if param.name==name { return result,"Duplicate parameter name" } }
        append(&result,Parameter{id=new_id(p),name=strings.clone(name),type_name=strings.clone(t)})
    }; return result,""
}
annotation :: proc(p:^Project,key:string) -> ^Annotation {
    for &a in p.annotations { if a.key==key { return &a } }; append(&p.annotations,Annotation{key=strings.clone(key)}); return &p.annotations[len(p.annotations)-1]
}
