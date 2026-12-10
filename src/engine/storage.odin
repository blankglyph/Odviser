package engine

import "base:runtime"
import "core:mem"
import "core:os"
import "core:fmt"
import "core:hash"
import "core:strings"
import "core:sync"
import "core:time"
import "core:path/filepath"
import "core:encoding/json"

join_path :: proc(parts:..string) -> string { path,_:=filepath.join(parts); return path }
resolve_path :: proc(root,path:string) -> string { if os.is_absolute_path(path) { return absolute_path(path) }; return absolute_path(join_path(root,path)) }
// Native smoke runs and tests use disposable projects outside the build tree.
// Parallel tests can read the same clock tick in the same process.
temporary_project_sequence:int
temporary_project_path :: proc(name:string) -> string {
    directory,err:=os.temp_directory(context.allocator)
    if err!=nil { panic("Cannot locate the temporary directory") }
    sequence:=sync.atomic_add(&temporary_project_sequence,1)
    return join_path(resolve_temporary_directory(directory),fmt.aprintf("odviser-%s-%d-%d-%d",name,os.get_pid(),time.now()._nsec,sequence))
}

metadata_dir :: proc(root:string) -> string { return join_path(root,".odviser") }
project_cache_dir :: proc(root:string) -> string { return join_path(metadata_dir(root),"cache") }

// Either background job can publish first, including after a cache reset.
// Create the ignore file once and preserve any project-specific rules.
ensure_cache_ignore :: proc(dir:string,owner:=Project_Root{}) -> string {
    ignore:=join_path(dir,".gitignore")
    if os.exists(ignore) { return "" }
    return write_metadata_file(ignore,transmute([]u8)string("# Rebuildable Odviser caches.\n*\n"),replace_existing=false,owner=owner)
}

project_path :: proc(root:string) -> string { return join_path(metadata_dir(root),"project.json") }
same_path :: proc(a,b:string) -> bool {
    context.allocator=context.temp_allocator
    left,right:=canonical_path(a),canonical_path(b)
    when ODIN_OS==.Windows { return strings.equal_fold(left,right) }
    return left==right
}
path_is_within :: proc(root,path:string) -> bool {
    a,b:=canonical_path(root),canonical_path(path)
    when ODIN_OS==.Windows { a=strings.to_lower(a,context.temp_allocator); b=strings.to_lower(b,context.temp_allocator) }
    return a==b || strings.has_prefix(b,cat(strings.trim_right(a,"/"),"/"))
}
validate_plain_path :: proc(path:string) -> string {
    current:=absolute_path(path)
    for {
        info,err:=os.lstat(current,context.temp_allocator)
        // The index and Memory workers can create the same parent directory
        // between these calls. Verify the newly visible entry before using it.
        if err!=nil && os.exists(current) {
            info,err=os.lstat(current,context.temp_allocator)
            if err!=nil { return "Cannot verify workspace path" }
        }
        if err==nil && info.type==.Symlink { return "Workspace and source paths cannot use symbolic links or junctions" }
        parent:=filepath.dir(current); if parent==current { break }; current=parent
    }
    return ""
}
// Only metadata in the opened source tree belongs to that project.
validate_project_metadata :: proc(root:string) -> string {
    if root=="" { return "No project folder is open" }
    return validate_plain_path(metadata_dir(root))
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
save_project :: proc(root:string,p:^Project,owner:=Project_Root{}) -> string {
    if p.exploration_source!="" && path_is_within(resolve_path(root,p.exploration_source),root) { return "Use the exploration workspace to save exploration metadata" }
    return write_project_file(project_path(root),p,owner)
}
write_project_file :: proc(path:string,p:^Project,owner:=Project_Root{}) -> string {
    if p.version!=FORMAT_VERSION { return "Unsupported project version" }
    root:=absolute_path(filepath.dir(filepath.dir(path)))
    data,e:=marshal_project(p,root); if e!=nil { return fmt.aprintf("Cannot encode project: %v",e) }
    return write_project_document(path,data,nil,owner=owner)
}
// Publish only complete files, including when two editor instances save.
write_metadata_file :: proc(path:string,data:[]u8,replace_existing:=true,require_new:=false,owner:=Project_Root{}) -> string {
    tmp,err:=stage_metadata_file(path,data,context.temp_allocator,owner)
    if err!="" { return err }
    defer remove_metadata(tmp,owner)
    return publish_staged_metadata(tmp,path,replace_existing,require_new,owner)
}
publish_staged_metadata :: proc(tmp,path:string,replace_existing,require_new:bool,owner:=Project_Root{}) -> string {
    parent,err:=metadata_parent(owner,path,false)
    if err!="" { return err }
    defer close_directory_handle(parent)
    when ODIN_OS!=.Windows {
        if parent!={} { return publish_metadata_at(parent,filepath.base(tmp),filepath.base(path),replace_existing,require_new) }
    }
    if !replace_existing || require_new {
        return publish_missing_metadata(tmp,path,require_new)
    } else if rename_err:=os.rename(tmp,path); rename_err!=nil { return fmt.aprintf("Cannot replace %s: %v",path,rename_err) }
    return ""
}

// Keep the temporary file beside the destination for atomic publication.
// The caller owns it until it is renamed or removed.
stage_metadata_file :: proc(path:string,data:[]u8,allocator:=context.allocator,owner:=Project_Root{}) -> (string,string) {
    file,tmp,failure:=open_metadata_stage(path,allocator,owner)
    if failure!="" { return "",failure }
    written,write_err:=os.write(file,data)
    close_err:=os.close(file)
    if write_err!=nil || close_err!=nil || written!=len(data) {
        remove_metadata(tmp,owner)
        return "",fmt.aprintf("Cannot finish writing %s",path)
    }
    return tmp,""
}
open_metadata_stage :: proc(path:string,allocator:mem.Allocator,owner:Project_Root) -> (^os.File,string,string) {
    if err:=validate_plain_path(path); err!="" { return nil,"",err }
    dir:=filepath.dir(path)
    parent,failure:=metadata_parent(owner,path,true)
    if failure!="" { return nil,"",failure }
    defer close_directory_handle(parent)
    file:^os.File; tmp:string
    when ODIN_OS!=.Windows {
        if parent!={} {
            name:=fmt.tprintf(".odviser-%d-%d-%d.tmp",os.get_pid(),time.now()._nsec,sync.atomic_add(&temporary_project_sequence,1))
            file,failure=open_metadata_at(parent,name,true)
            if failure!="" { return nil,"",failure }
            tmp=strings.clone(join_path(dir,name),allocator)
        }
    }
    if file==nil {
        if err:=os.make_directory_all(dir); err!=nil && err!=.Exist { return nil,"",fmt.aprintf("Cannot create %s: %v",dir,err) }
        err:os.Error
        file,err=os.create_temp_file(dir,".odviser-*.tmp"); if err!=nil { return nil,"",fmt.aprintf("Cannot create a temporary file in %s: %v",dir,err) }
        tmp=strings.clone(os.name(file),allocator)
    }
    return file,tmp,""
}
load_project :: proc(root:string) -> (p:Project,err:string) {
    return load_project_file(project_path(root))
}
load_project_file :: proc(path:string) -> (p:Project,err:string) {
    data,e:=os.read_entire_file(path,runtime.heap_allocator()); if e!=nil { return new_project(),fmt.aprintf("Cannot read project: %v",e) }
    defer delete(data,runtime.heap_allocator())
    return decode_project_file(path,data)
}
decode_project_file :: proc(path:string,data:[]u8,exploration:=false) -> (p:Project,err:string) {
    if exploration {
        // Current alpha documents may include two retired fields. Accept
        // those names without allowing arbitrary fields in files we replace.
        document:struct {
            using _:Project,
            exploration_source_version:int,
            exploration_primary_hash:string,
        }
        if j:=json.unmarshal(data,&document,spec=.JSON,flags={.Disallow_Unknown_Fields,.Disallow_Integer_Wrap}); j!=nil {
            return p,fmt.aprintf("Invalid project JSON: %v",j)
        }
        p=document
    } else if j:=json.unmarshal(data,&p); j!=nil {
        return p,fmt.aprintf("Invalid project JSON: %v",j)
    }
    restore_literal_bytes(&p)
    if !normalize_project(&p) { return p,"Unsupported project version; source and project were left intact" }
    root:=absolute_path(filepath.dir(filepath.dir(path)))
    project_identities(&p,root,false)
    return
}
write_generated :: proc(root:string,p:^Project,files:[]Generated_File,owner:=Project_Root{}) -> string {
    if !project_root_current(owner) { return ROOT_CHANGED }
    if p.exploration_source!="" { return "Generation is disabled for read-only exploration workspaces" }
    if err:=validate_plain_path(project_path(root)); err!="" { return err }
    // Preflight every output before writing any file.
    for file in files {
        relative,inside:=relative_path(root,file.path); if !inside || relative==".." || strings.has_prefix(relative,"../") { return "Generated output must stay inside the project directory" }
        for path in ([]string{file.path,cat(file.path,".tmp"),cat(file.path,".map.json")}) {
            if err:=validate_plain_path(path); err!="" { return err }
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
    }; return save_project(root,p,owner)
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
