package engine

import "base:runtime"
import "core:os"
import "core:fmt"
import "core:strings"
import "core:hash"
import "core:path/filepath"
import ast "core:odin/ast"
import parser "core:odin/parser"
import tokenizer "core:odin/tokenizer"
import "core:mem"
import "core:sync"
import "core:thread"
import "core:slice"

Catalog_Kind :: enum { Package, Import, Procedure, Overload, Type, Constant, Global, Foreign }
Foreign_Role :: enum { None, Library, Binding, Export, Variable }
Catalog_Entry :: struct {
    key, name, package_name, package_path, signature, documentation, members, restrictions, foreign_link_name: string,
    kind: Catalog_Kind,
    source: Source_Location,
    params, results: [dynamic]Parameter,
    body: ^ast.Stmt,
    declared_type, value: ^ast.Expr,
    file: ^ast.File,
    callable, active, conditional, project_source, test_file, nested_literal: bool,
    foreign_c_abi:bool,
    foreign_role:Foreign_Role,
    foreign_library:string,
    foreign_paths:[]string,
    foreign_pending:^Foreign_Link_Inputs,
}
Relation_Kind :: enum { Import, Call, Type, Data }
Relationship_Category :: enum { Call, Type, Data, Import, Uncertain }
Relationship_Filter :: bit_set[Relationship_Category]
ALL_RELATIONSHIP_CATEGORIES :: Relationship_Filter{.Call,.Type,.Data,.Import,.Uncertain}

relationship_category :: proc(kind:Relation_Kind,uncertain:=false) -> Relationship_Category {
    if uncertain { return .Uncertain }
    switch kind {
    case .Call: return .Call
    case .Type: return .Type
    case .Data: return .Data
    case .Import: return .Import
    }
    return .Uncertain
}
Relation :: struct {
    from_key, to_key, label: string,
    kind:Relation_Kind,
    unresolved, conditional:bool,
    source:Source_Location,
    // Dependency literals without indexed bodies remain outside direct call paths.
    nested_procedure:bool `json:"nested_procedure,omitempty"`,
}
Catalog :: struct {
    // Optional editor snapshots, separate from Odin declarations and analysis.
    asm_index:^Asm_Index,
    ld_index:^LD_Index,
    c_index:^C_Index,
    excluded:[dynamic]Excluded_Source, // physical rows for restoring analysis scope in Explorer
    entries: [dynamic]Catalog_Entry,
    relations: [dynamic]Relation,
    diagnostics: [dynamic]Diagnostic,
    // Keep physical containers even when they contain no declarations.
    directories: [dynamic]string,
    files: [dynamic]^ast.File,
    file_activity:map[^ast.File]bool, // Also available for cached files before syntax arrives.
    test_scope:Catalog_Test_Scope,
    file_count: int,
    root: string,
    build_target:string,
    build_defines:[]string,
    analysis_configuration:u64,
    analysis_settings:Config,
    git_ignore:^Git_Ignore,
    imported_directories:[dynamic]string, // includes source-visible imports that had no files yet
    // Set when the owning job asked indexing to stop; the catalog is incomplete.
    cancelled:bool,
    unreadable_source:string, // First file or directory missing from this snapshot due to a read error.
    // Every indexed file with the size, time, and content hash it was indexed from,
    // so the editor can tell when source on disk no longer matches the catalog.
    sources:[dynamic]Catalog_Source,
    navigation:Catalog_Navigation,
    // Declarations and relations are complete. A pending file holds its source
    // until the editor requests its tree, or an eager caller completes the batch.
    syntax_pending:bool,
    syntax_store:^Syntax_Store,
    pending_syntax:map[^ast.File]Pending_Syntax,
    syntax_stale:bool,
}
Catalog_Source :: struct { path:string, size,modified:i64, hash:u64 }
Import_Binding :: struct { file, alias, path: string }
Index_State :: struct { catalog: ^Catalog, config: ^Config, bindings: [dynamic]Import_Binding, pending: [dynamic]string, seen,explicit_packages: map[string]bool, symbol_indices,symbol_counts:map[string]int, binding_paths:map[string]string, job:^Job,
    guard:^Source_Guard,
    asm_files,ld_files:[dynamic]string,
    // Per-file and per-path facts reused by every declaration and import; maps start empty.
    file_facts:map[^ast.File]Index_File_Facts, path_exists:map[string]bool,
    excluded_packages:map[string]bool, // package directory had only excluded files
    pending_test_imports:map[string][dynamic]string, // imports from packages whose production status is not yet known
    // Index cache input (may be nil) and per-file build records; see index_cache.odin.
    cache:^Index_Cache, record_queries:bool, builds:[dynamic]Index_File_Build,
    // Parallel to catalog.entries once all packages are indexed.
    infos:[]Index_Entry_Info,
    reference_chunks:[dynamic]Reference_Chunk, query_spans:[][2]int,
    // Set once the catalog is visible to the editor; the catalog must not change afterwards.
    published:bool }
Index_File_Facts :: struct { active,private:bool, package_path,canonical_file:string }
index_file_facts :: proc(s:^Index_State,file:^ast.File) -> Index_File_Facts {
    if facts,known:=s.file_facts[file]; known { return facts }
    facts:=Index_File_Facts{active=file_active(file,s.config),private=parser.parse_file_tags(file^).private!=.Public,package_path=canonical_path(filepath.dir(file.fullpath)),canonical_file=canonical_path(file.fullpath)}
    s.file_facts[file]=facts; return facts
}
index_path_exists :: proc(s:^Index_State,path:string) -> bool {
    if exists,known:=s.path_exists[path]; known { return exists }
    exists:=!git_ignored(s.catalog.git_ignore,path) && source_exclusion(s.config.exclusions,s.catalog.root,path,true,s.catalog.test_scope)==.None && os.exists(path); s.path_exists[path]=exists; return exists
}
// Indexing checks this between files and declarations so destroy_job can join promptly.
index_cancelled :: proc(s:^Index_State) -> bool {
    if s.published { return s.job!=nil && is_stopping(s.job) }
    if s.catalog.cancelled { return true }
    if s.job!=nil && is_stopping(s.job) { s.catalog.cancelled=true }
    return s.catalog.cancelled
}
absolute_path :: proc(path:string) -> string {
    // Linux realpath requires an existing file; generated destinations need lexical paths.
    value:=path
    if !os.is_absolute_path(value) {
        cwd,err:=os.get_working_directory(context.allocator)
        if err!=nil { return path }
        value=join_path(cwd,value)
    }
    cleaned,err:=filepath.clean(value)
    if err!=nil { return value }
    return cleaned
}
replace_text :: proc(text,old,new_text:string) -> string { v,_:=strings.replace_all(text,old,new_text); return v }
canonical_path :: proc(path:string) -> string { return replace_text(absolute_path(path),"\\","/") }
// Pass context.temp_allocator from drawing code; the default allocator keeps the result.
relative_path :: proc(from,to:string,allocator:=context.allocator) -> (string,bool) {
    path,err:=filepath.rel(from,to,allocator)
    result,_:=strings.replace_all(path,"\\","/",allocator)
    return result,err==nil
}
source_slice :: proc(file:^ast.File,node:^ast.Node) -> string {
    if file==nil || node==nil { return "" }
    // The parser keeps a leading #soa on the container's tag, outside its span.
    start:=node.pos.offset; tag:^ast.Expr
    #partial switch n in node.derived {
    case ^ast.Array_Type: tag=n.tag
    case ^ast.Dynamic_Array_Type: tag=n.tag
    case ^ast.Fixed_Capacity_Dynamic_Array_Type: tag=n.tag
    case ^ast.Pointer_Type: tag=n.tag
    }
    if tag!=nil { start=min(start,tag.pos.offset) }
    a,b:=clamp(start,0,len(file.src)),clamp(node.end.offset,0,len(file.src))
    if b<a { return "" }; return file.src[a:b]
}
location :: proc(node:^ast.Node) -> Source_Location { if node==nil { return {} }; return Source_Location{file=node.pos.file,line=node.pos.line,column=node.pos.column,offset=node.pos.offset,end_offset=node.end.offset} }
comments_text :: proc(group:^ast.Comment_Group) -> string { if group==nil { return "" }; b:strings.Builder; for token in group.list { strings.write_string(&b,token.text); strings.write_string(&b,"\n") }; return strings.to_string(b) }
name_of :: proc(expr:^ast.Expr) -> string { if expr==nil { return "" }; if id,ok:=expr.derived.(^ast.Ident); ok { return id.name }; return "" }
signature_params :: proc(file:^ast.File,list:^ast.Field_List) -> [dynamic]Parameter {
    result:[dynamic]Parameter; if list==nil { return result }
    for field in list.list {
        t:=source_slice(file,field.type); if t=="" { t="?" }
        // The parser's Ellipsis span starts at the element type.
        if field.type!=nil {
            if _,variadic:=field.type.derived.(^ast.Ellipsis); variadic && !strings.has_prefix(t,"..") { t=cat("..",t) }
        }
        if len(field.names)==0 { append(&result,Parameter{name=fmt.aprintf("result%d",len(result)),type_name=t}) }
        for name in field.names { append(&result,Parameter{name=name_of(name),type_name=t}) }
    }; return result
}
// The compiler compares target names bytewise, but the parser also folds
// Unicode lookalikes. Only the OS name before a subtarget colon matters.
ascii_target_part :: proc(part:string) -> string {
    for i in 0..<len(part) {
        if part[i]==':' { break }
        if part[i]>=0x80 { return "" }
    }
    return part
}

// Like Odin's is_excluded_target_filename, only a trailing OS or arch
// can make the preceding part significant. Leave _test in place.
filename_matches_target :: proc(path:string,target:parser.Build_Target) -> bool {
    name:=filepath.stem(path)
    if strings.has_prefix(name,".") { return false }
    split:=strings.last_index_byte(name,'_')
    if split<0 { return true }
    last:=ascii_target_part(name[split+1:])
    previous:=ascii_target_part(name[strings.last_index_byte(name[:split],'_')+1:split])
    if last_os,_:=parser.get_build_os_from_string(last); last_os!=.Unknown {
        arch:=parser.get_build_arch_from_string(previous)
        return last_os==target.os && (arch==.Unknown || arch==target.arch)
    }
    if last_arch:=parser.get_build_arch_from_string(last); last_arch!=.Unknown {
        previous_os,_:=parser.get_build_os_from_string(previous)
        return last_arch==target.arch && (previous_os==.Unknown || previous_os==target.os)
    }
    return true
}
file_active :: proc(file:^ast.File,config:^Config) -> bool {
    target:=parser.Build_Target{os=ODIN_OS,arch=ODIN_ARCH}
    if config.target!="" {
        os_name,_,rest:=strings.partition(config.target,"_")
        arch_name,_,_:=strings.partition(rest,"_")
        if build_os,_:=parser.get_build_os_from_string(ascii_target_part(os_name)); build_os!=.Unknown { target.os=build_os }
        if arch:=parser.get_build_arch_from_string(ascii_target_part(arch_name)); arch!=.Unknown { target.arch=arch }
    }
    return filename_matches_target(file.fullpath,target) && parser.match_build_tags(parser.parse_file_tags(file^),target)
}
import_destination :: proc(config:^Config,package_path,path:string) -> string {
    if strings.contains(path,":") {
        parts:=strings.split(path,":",context.temp_allocator); if len(parts)!=2 { return "" }
        if parts[0]=="core" || parts[0]=="vendor" || parts[0]=="base" { if config.odin_root=="" { return "" }; return canonical_path(join_path(config.odin_root,parts[0],parts[1])) }
        for collection in config.collections { if collection.name==parts[0] { return canonical_path(join_path(collection.path,parts[1])) } }; return ""
    }; return canonical_path(join_path(package_path,path))
}
Foreign_Attribute :: struct { value:string, present:bool, expr:^ast.Expr }
Foreign_Block_Attributes :: struct { prefix,suffix,convention:Foreign_Attribute, library:string }
Foreign_Link_Inputs :: struct { link,prefix,suffix:Foreign_Attribute, block:Foreign_Block_Attributes }

foreign_string_attribute :: proc(attrs:[]^ast.Attribute,name:string) -> Foreign_Attribute {
    for attr in attrs { for elem in attr.elems {
        if f,ok:=elem.derived.(^ast.Field_Value); ok && name_of(f.field)==name {
            expr:=ast.unparen_expr(f.value)
            if lit,ok:=expr.derived.(^ast.Basic_Lit); ok && lit.tok.kind==.String {
                if value,decoded:=strconv_unquote(lit.tok.text); decoded { return {value,true,nil} }
            }
            return {"",true,expr}
        }
    } }
    return {}
}

foreign_link_inputs :: proc(attrs:[]^ast.Attribute,block:Foreign_Block_Attributes) -> Foreign_Link_Inputs {
    return {foreign_string_attribute(attrs,"link_name"),foreign_string_attribute(attrs,"link_prefix"),
            foreign_string_attribute(attrs,"link_suffix"),block}
}

foreign_pending_inputs :: proc(inputs:Foreign_Link_Inputs) -> ^Foreign_Link_Inputs {
    if inputs.link.expr!=nil || inputs.prefix.expr!=nil || inputs.suffix.expr!=nil ||
       inputs.block.prefix.expr!=nil || inputs.block.suffix.expr!=nil || inputs.block.convention.expr!=nil {
        pending:=new(Foreign_Link_Inputs); pending^=inputs; return pending
    }
    return nil
}

foreign_block_attributes :: proc(n:^ast.Foreign_Block_Decl) -> Foreign_Block_Attributes {
    return {foreign_string_attribute(n.attributes[:],"link_prefix"),foreign_string_attribute(n.attributes[:],"link_suffix"),
            foreign_string_attribute(n.attributes[:],"default_calling_convention"),name_of(n.foreign_library)}
}

foreign_exported :: proc(attrs:[]^ast.Attribute) -> bool {
    for attr in attrs { for elem in attr.elems {
        if name_of(elem)=="export" { return true }
        if f,ok:=elem.derived.(^ast.Field_Value); ok && name_of(f.field)=="export" && name_of(f.value)=="true" { return true }
    } }
    return false
}

foreign_symbol :: proc(inputs:Foreign_Link_Inputs,name:string) -> string {
    link,prefix,suffix:=inputs.link,inputs.prefix,inputs.suffix
    if link.present {
        if link.expr!=nil { return "" }
        if link.value!="" {
            // An explicit link name replaces inherited affixes. Odin rejects
            // nonempty affixes on the same declaration as the explicit name.
            if prefix.expr!=nil || prefix.value!="" || suffix.expr!=nil || suffix.value!="" { return "" }
            return link.value
        }
    }
    if !prefix.present { prefix=inputs.block.prefix; prefix.value=strings.trim_space(prefix.value) }
    if !suffix.present { suffix=inputs.block.suffix; suffix.value=strings.trim_space(suffix.value) }
    if prefix.expr!=nil || suffix.expr!=nil { return "" }
    return cat(prefix.value,name,suffix.value)
}

foreign_c_convention :: proc(cc:ast.Proc_Calling_Convention,block:Foreign_Attribute) -> bool {
    if text,explicit:=cc.(string); explicit {
        value,_:=strconv_unquote(text)
        return value=="c" || value=="cdecl"
    }
    return !block.present || block.expr==nil && (block.value=="c" || block.value=="cdecl")
}

index_declaration :: proc(s:^Index_State,file:^ast.File,stmt:^ast.Stmt,conditional:=false,foreign_block:^Foreign_Block_Attributes=nil) {
    if stmt==nil { return }
    #partial switch n in stmt.derived {
    case ^ast.Block_Stmt: for child in n.stmts { index_declaration(s,file,child,conditional,foreign_block) }
    case ^ast.When_Stmt: index_declaration(s,file,n.body,true,foreign_block); index_declaration(s,file,n.else_stmt,true,foreign_block)
    case ^ast.Foreign_Block_Decl:
        block:=foreign_block_attributes(n)
        index_declaration(s,file,n.body,conditional,&block)
    case ^ast.Foreign_Import_Decl:
        facts:=index_file_facts(s,file)
        name:=name_of(n.name)
        paths:=make([]string,len(n.fullpaths))
        for path,i in n.fullpaths {
            text:=source_slice(file,path)
            value,ok:=strconv_unquote(text)
            paths[i]=value if ok else text
        }
        append(&s.catalog.entries,Catalog_Entry{key=cat(facts.canonical_file,"::foreign:",name),name=name,kind=.Foreign,
            foreign_role=.Library,foreign_library=name,foreign_paths=paths,conditional=conditional,
            package_name=file.pkg_name,package_path=facts.package_path,signature=source_slice(file,n),source=location(n),active=facts.active,file=file})
    case ^ast.Value_Decl:
        facts:=index_file_facts(s,file); private:=facts.private || strings.contains(source_slice(file,n),"@(private")
        for name_expr,i in n.names {
            name:=name_of(name_expr); if name=="" { continue }
            package_path:=facts.package_path
            entry:=Catalog_Entry{key=cat(package_path,"::",name),name=name,package_name=file.pkg_name,package_path=package_path,source=location(n),kind=.Constant,signature=source_slice(file,n),documentation=comments_text(n.docs),file=file,active=facts.active,conditional=conditional,declared_type=n.type}
            if n.is_mutable {
                entry.kind=.Global
                if foreign_block!=nil {
                    entry.foreign_role=.Variable
                    entry.foreign_library=foreign_block.library
                    inputs:=foreign_link_inputs(n.attributes[:],foreign_block^)
                    entry.foreign_pending=foreign_pending_inputs(inputs)
                    entry.foreign_link_name=foreign_symbol(inputs,name)
                }
            }
            if conditional { entry.restrictions="conditional declaration" }
            if private { entry.restrictions=cat(entry.restrictions," private; visibility depends on caller") }
            if i<len(n.values) {
                value:=n.values[i]
                entry.value=value
                #partial switch v in value.derived {
                case ^ast.Proc_Lit:
                    entry.kind=.Procedure
                    if foreign_block!=nil || foreign_exported(n.attributes[:]) {
                        block:Foreign_Block_Attributes
                        if foreign_block!=nil {
                            block=foreign_block^
                            entry.kind=.Foreign; entry.foreign_role=.Binding; entry.foreign_library=block.library
                        } else {
                            entry.foreign_role=.Export
                        }
                        inputs:=foreign_link_inputs(n.attributes[:],block)
                        entry.foreign_pending=foreign_pending_inputs(inputs)
                        entry.foreign_link_name=foreign_symbol(inputs,name)
                        entry.foreign_c_abi=(foreign_block!=nil || v.type.calling_convention!=nil) &&
                            foreign_c_convention(v.type.calling_convention,block.convention)
                    }
                    entry.params=signature_params(file,v.type.params); entry.results=signature_params(file,v.type.results)
                    entry.signature=cat(name," :: ",source_slice(file,v.type)); entry.body=v.body
                    entry.callable=!v.type.generic && !conditional && entry.active
                    for param in entry.params { if !safe_type(param.type_name) || !valid_identifier(param.name) { entry.callable=false } }
                    for result in entry.results { if !safe_type(result.type_name) { entry.callable=false } }
                case ^ast.Proc_Group: entry.kind=.Overload; entry.callable=false
                case ^ast.Struct_Type: entry.kind=.Type; entry.members=source_slice(file,v.fields)
                case ^ast.Enum_Type,^ast.Union_Type,^ast.Array_Type,^ast.Dynamic_Array_Type,^ast.Fixed_Capacity_Dynamic_Array_Type,^ast.Map_Type,^ast.Distinct_Type,^ast.Pointer_Type,^ast.Multi_Pointer_Type,^ast.Proc_Type,^ast.Bit_Set_Type,^ast.Helper_Type,^ast.Bit_Field_Type,^ast.Matrix_Type: entry.kind=.Type; entry.members=source_slice(file,value)
                }
            }
            if entry.value==nil && len(n.values)==1 { entry.value=n.values[0] }
            append(&s.catalog.entries,entry)
        }
    }
}
// Syntax-tree pointers of one declaration entry.
Entry_Syntax :: struct { body:^ast.Stmt, declared_type,value:^ast.Expr, foreign_pending:^Foreign_Link_Inputs }
// Restore declaration syntax, including unevaluated link attributes, from
// the exact cached source. The entry order must match index_declaration.
locate_declaration_syntax :: proc(file:^ast.File,entries:[]Catalog_Entry,out:[]Entry_Syntax) -> bool {
    next:=0
    visit :: proc(stmt:^ast.Stmt,entries:[]Catalog_Entry,out:[]Entry_Syntax,next:^int,block:^ast.Foreign_Block_Decl=nil) -> bool {
        if stmt==nil { return true }
        #partial switch n in stmt.derived {
        case ^ast.Block_Stmt: for child in n.stmts { if !visit(child,entries,out,next,block) { return false } }
        case ^ast.When_Stmt: return visit(n.body,entries,out,next,block) && visit(n.else_stmt,entries,out,next,block)
        case ^ast.Foreign_Block_Decl: return visit(n.body,entries,out,next,n)
        case ^ast.Foreign_Import_Decl:
            if next^>=len(entries) || entries[next^].name!=name_of(n.name) || entries[next^].source.offset!=n.pos.offset { return false }
            out[next^]={}; next^+=1
        case ^ast.Value_Decl:
            for name_expr,i in n.names {
                name:=name_of(name_expr); if name=="" { continue }
                if next^>=len(entries) || entries[next^].name!=name || entries[next^].source.offset!=n.pos.offset { return false }
                syntax:=Entry_Syntax{declared_type=n.type}
                entry:=&entries[next^]
                if entry.foreign_role==.Binding || entry.foreign_role==.Export || entry.foreign_role==.Variable {
                    attrs:Foreign_Block_Attributes
                    if block!=nil { attrs=foreign_block_attributes(block) }
                    inputs:=foreign_link_inputs(n.attributes[:],attrs)
                    syntax.foreign_pending=foreign_pending_inputs(inputs)
                }
                if i<len(n.values) {
                    syntax.value=n.values[i]
                    if literal,ok:=syntax.value.derived.(^ast.Proc_Lit); ok { syntax.body=literal.body }
                }
                if syntax.value==nil && len(n.values)==1 { syntax.value=n.values[0] }
                out[next^]=syntax; next^+=1
            }
        }
        return true
    }
    for decl in file.decls { if !visit(decl,entries,out,&next) { return false } }
    if next!=len(entries) {
        ordinary:=next
        for i in 0..<ordinary {
            literals:=catalog_literals(file,entries[i].name,out[i].value)
            defer delete(literals)
            for literal in literals {
                n:=literal.node
                if next>=len(entries) || !entries[next].nested_literal || entries[next].source!=location(n) { return false }
                out[next]={value=n,body=n.body}; next+=1
            }
        }
    }
    return next==len(entries)
}
// The desktop's assembly and linker-script indexes use the same project
// boundary and exclusion rules. Return the bytes used for both highlighting
// and navigation, including for files with no navigable symbols.
read_editor_index_source :: proc(c:^Catalog,path,description:string) -> (string,bool) {
    if !path_is_within(c.root,path) || validate_plain_path(path)!="" || !os.is_file(path) { return "",false }
    why:=source_exclusion(c.analysis_settings.exclusions,c.root,path,false,c.test_scope)
    if why!=.None { append(&c.excluded,Excluded_Source{path,false,why}); return "",false }
    data,err:=os.read_entire_file(path,context.allocator)
    if err!=nil {
        append(&c.diagnostics,Diagnostic{warning=true,message=cat("Cannot read ",description," ",path)})
        return "",false
    }
    return string(data),true
}

// One package directory of a parse wave. Files keep directory order.
Catalog_Package_Files :: struct { path:string, found,ignored_odin,has_compiler,excluded,read_failed:bool, files:[dynamic]Catalog_Parsed_File, asm_files,ld_files:[dynamic]string }
// A file read for indexing. Files whose content hash matches an index cache record
// are not parsed: record is set, and file is a placeholder holding path, package
// name, and source text.
Catalog_Parsed_File :: struct { fullpath:string, size,modified:i64, hash:u64, file:^ast.File, record:^Index_File_Record, ok,read,syntax_ready,test_tag:bool, syntax:[]Entry_Syntax }
markdown_path :: proc(name:string) -> bool {
    return len(name)>=3 && strings.equal_fold(name[len(name)-3:],".md") ||
           len(name)>=9 && strings.equal_fold(name[len(name)-9:],".markdown")
}

// Collect non-Odin paths even in directories without an Odin package.
// Only the editor's project walk supplies a Markdown destination.
catalog_directory_entry :: proc(pkg:^Catalog_Package_Files,children:^[dynamic]string,name:string,directory:bool,size,modified:i64,markdown_paths:^[dynamic]string,ignore:^Git_Ignore) {
    if ignore!=nil && len(ignore.paths)>0 {
        context.allocator=context.temp_allocator
        if git_ignored(ignore,join_path(pkg.path,name)) {
            if !directory && strings.has_suffix(name,".odin") { pkg.ignored_odin=true }
            return
        }
    }
    if directory {
        if children!=nil && name!="." && name!=".." && !catalog_skip_directory(name) {
            append(children,canonical_path(join_path(pkg.path,name)))
        }
    } else if name=="odin" || name=="odin.exe" { pkg.has_compiler=true }
    else if children!=nil && asm_source_path(name) {
        append(&pkg.asm_files,join_path(pkg.path,name))
    } else if children!=nil && ld_source_path(name) {
        append(&pkg.ld_files,join_path(pkg.path,name))
    } else if strings.has_suffix(name,".odin") {
        append(&pkg.files,Catalog_Parsed_File{fullpath=join_path(pkg.path,name),size=size,modified=modified})
        pkg.found=true
    } else if markdown_paths!=nil && markdown_path(name) {
        append(markdown_paths,join_path(pkg.path,name))
    }
}

discover_catalog_packages :: proc(s:^Index_State) -> (wave:[dynamic]Catalog_Package_Files) {
    c:=s.catalog
    if c.git_ignore==nil { c.git_ignore=load_git_ignore(c.root,s.config.exclusions,s.job) }
    roots:[dynamic]string; append(&roots,c.root)
    for root in s.config.library_roots { append(&roots,canonical_path(root)) }
    for base in roots {
        markdown_paths:^[dynamic]string
        if base==c.root && s.job!=nil && s.job.collect_markdown { markdown_paths=&s.job.markdown_paths }
        dirs:[dynamic]string; append(&dirs,base)
        for i:=0; i<len(dirs); i+=1 {
            if index_cancelled(s) { return }
            path:=dirs[i]; if s.seen[path] { continue }; s.seen[path]=true
            first_child:=len(dirs)
            pkg:=analysis_catalog_directory(s,path,&dirs,explicit_root=i==0,markdown_paths=markdown_paths)
            // Only the explicit directory walk requires each directory to
            // exist. Import resolution also probes optional package paths.
            if pkg.read_failed && c.unreadable_source=="" { c.unreadable_source=path }
            // A bundled compiler ships its own standard library and examples.
            // Discover these on explicit request or import, just like an
            // installed toolchain, without hiding neighboring vendored code.
            if pkg.has_compiler && !slice.contains(roots[:],path) &&
               os.is_file(join_path(path,"base","runtime","core.odin")) && os.is_directory(join_path(path,"core")) {
                resize(&dirs,first_child)
            }
            for child in dirs[first_child:] {
                if path_is_within(c.root,child) { append(&c.directories,child) }
            }
            if s.job!=nil && len(pkg.asm_files)+len(pkg.ld_files)>0 && path_is_within(c.root,path) {
                if s.job.index_asm { append(&s.asm_files,..pkg.asm_files[:]) }
                if s.job.index_ld { append(&s.ld_files,..pkg.ld_files[:]) }
            }
            if pkg.found { append(&wave,pkg); s.explicit_packages[path]=true }
        }
    }
    for path in s.config.loaded_packages {
        canonical:=canonical_path(path); s.explicit_packages[canonical]=true
        if s.seen[canonical] { continue }; s.seen[canonical]=true
        if pkg:=analysis_catalog_directory(s,canonical,nil); pkg.found { append(&wave,pkg) }
    }
    return
}
parse_catalog_source :: proc(fullpath,src:string) -> (file:^ast.File,ok:bool) {
    bench_begin:=bench_now(); defer bench_end(.syntax_tasks,bench_begin)
    file=new(ast.File); file.fullpath=strings.clone(fullpath); file.src=src
    p:=parser.default_parser()
    // Syntax failures stay visible in the catalog; parsing never writes source.
    p.err=proc(pos:tokenizer.Pos,format:string,args:..any) {}; p.warn=p.err
    ok=parser.parse_file(&p,file); return
}
parse_catalog_file :: proc(task:^Catalog_Parsed_File,cache:^Index_Cache,store:^Syntax_Store,exclude_tests:bool) {
    data,e:=os.read_entire_file(task.fullpath,context.allocator); if e!=nil { return }
    task.test_tag=source_has_test_tag(string(data))
    if exclude_tests && task.test_tag { delete(data); task.read=true; return }
    task.size=i64(len(data)); task.hash=hash.fnv64a(data)
    if cache!=nil {
        block,found:=cache.files[task.fullpath]
        if found && block.hash==task.hash && block.size==task.size {
            if record:=load_index_record(cache,block); record!=nil {
            bench_add(.cached_files,1)
                if tree:=find_stored_syntax(store,task.fullpath,string(data),task.hash); tree!=nil {
                    task.file=tree.file; task.ok=tree.ok; task.read=true; task.syntax_ready=true
                    task.syntax=make([]Entry_Syntax,len(record.entries))
                    if locate_declaration_syntax(tree.file,record.entries,task.syntax) { task.record=record }
                } else {
                    file:=new(ast.File); file.fullpath=task.fullpath; file.src=string(data); file.pkg_name=record.package_name
                    task.file=file; task.record=record; task.ok=record.parsed_ok; task.read=true
                }
                return
            }
        }
    }
    if store!=nil {
        tree:=store_parsed_syntax(store,task.fullpath,string(data),task.hash)
        task.file=tree.file; task.ok=tree.ok
    } else { task.file,task.ok=parse_catalog_source(task.fullpath,string(data)) }
    task.read=true; task.syntax_ready=true
}
CATALOG_PARSE_MAX_WORKERS :: 8
CATALOG_PARSE_MIN_PARALLEL_FILES :: 8
// Independent indexing tasks claimed by worker threads in index order.
Parallel_Index_Work :: struct { count,next:int, job:^Job, blocks:mem.Mutex_Allocator, data:rawptr, run:proc(data:rawptr,index:int) }
// Each worker allocates from its own arena whose blocks come, under a mutex, from
// the indexing allocator. The blocks therefore share the catalog's lifetime; the
// worker arena headers are discarded without freeing them.
parallel_index_worker :: proc(t:^thread.Thread) {
    work:=(^Parallel_Index_Work)(t.data)
    blocks:=mem.mutex_allocator(&work.blocks)
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena,blocks,blocks)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    for {
        index:=sync.atomic_add(&work.next,1); if index>=work.count { break }
        if work.job!=nil && is_stopping(work.job) { break }
        work.run(work.data,index)
    }
}
// Run count tasks, on worker threads when there are at least min_parallel of them.
// Tasks only read shared state and write their own results.
run_parallel_index :: proc(s:^Index_State,count:int,data:rawptr,run:proc(data:rawptr,index:int),min_parallel:=CATALOG_PARSE_MIN_PARALLEL_FILES) {
    workers:=min(os.get_processor_core_count(),CATALOG_PARSE_MAX_WORKERS,count)
    if workers<=1 || count<min_parallel {
        for index in 0..<count { if index_cancelled(s) { return }; run(data,index) }
        return
    }
    work:=Parallel_Index_Work{count=count,job=s.job,data=data,run=run}
    mem.mutex_allocator_init(&work.blocks,context.allocator)
    // Create every thread before starting any: afterwards only the workers allocate, through the mutex.
    threads:=make([]^thread.Thread,workers)
    for &t in threads { t=thread.create(parallel_index_worker); t.data=&work }
    for t in threads { thread.start(t) }
    for t in threads { thread.join(t) }
    for t in threads { thread.destroy(t) }
}
Catalog_Read_Tasks :: struct { tasks:[]^Catalog_Parsed_File, cache:^Index_Cache, store:^Syntax_Store, job:^Job, exclude_tests:bool }
// Read every file of a wave, parsing those the index cache cannot supply. The caller
// indexes the results afterwards in wave order.
parse_catalog_wave :: proc(s:^Index_State,wave:[]Catalog_Package_Files,stage:Index_Stage) {
    tasks:[dynamic]^Catalog_Parsed_File
    for &pkg in wave { for &file in pkg.files { append(&tasks,&file) } }
    index_stage(s.job,stage,len(tasks))
    // Start the largest files first so one late large file does not leave the other workers idle.
    slice.sort_by(tasks[:],proc(a,b:^Catalog_Parsed_File) -> bool { return a.size>b.size })
    data:=Catalog_Read_Tasks{tasks[:],s.cache,s.catalog.syntax_store,s.job,s.config.exclusions.tests}
    run_parallel_index(s,len(tasks),&data,proc(data:rawptr,index:int) {
        work:=(^Catalog_Read_Tasks)(data); parse_catalog_file(work.tasks[index],work.cache,work.store,work.exclude_tests)
        index_advance(work.job)
    })
}
// Index one read package on the indexing thread. Waves are indexed in pending
// order, so entries, relations, and newly pending imports keep a deterministic order.
// A file reused from the index cache contributes its recorded declarations and
// imports in exactly the order its parse would have produced them.
index_catalog_package :: proc(s:^Index_State,pkg:^Catalog_Package_Files) {
    path:=pkg.path; package_file:^ast.File; package_build:=-1
    root:=s.catalog.root
    project_source:=path==root || strings.has_prefix(path,cat(root,"/"))
    test_directory:=source_test_directory(path,root)
    skipped_tag:=false
    for task in pkg.files {
        if !task.read {
            if s.catalog.unreadable_source=="" { s.catalog.unreadable_source=task.fullpath }
            continue
        }
        if task.test_tag {
            s.catalog.test_scope.tagged_files[canonical_path(task.fullpath)]=true
            if s.config.exclusions.tests {
                append(&s.catalog.excluded,{task.fullpath,false,.Tests}); skipped_tag=true; continue
            }
        }
        file,ok,record:=task.file,task.ok,task.record
        if record!=nil { s.file_facts[file]=Index_File_Facts{active=record.active,private=record.private,package_path=canonical_path(filepath.dir(file.fullpath)),canonical_file=canonical_path(file.fullpath)} }
        append(&s.catalog.files,file)
        append(&s.catalog.sources,Catalog_Source{path=task.fullpath,size=task.size,modified=task.modified,hash=task.hash})
        build:=Index_File_Build{file=file,source=s.catalog.sources[len(s.catalog.sources)-1],parsed_ok=ok,record=record,syntax=task.syntax_ready,walk=record==nil}
        file_is_active:=index_file_facts(s,file).active
        s.catalog.file_activity[file]=file_is_active
        if package_file==nil { package_file=file; package_build=len(s.builds) } else {
            package_active:=index_file_facts(s,package_file).active
            if !package_active && file_is_active || package_active==file_is_active && explicit_test_file(package_file.fullpath,s.catalog.test_scope) && !explicit_test_file(file.fullpath,s.catalog.test_scope) { package_file=file; package_build=len(s.builds) }
        }
        s.catalog.file_count+=1
        if !ok {
            active:=file_is_active; message:="Syntax errors while indexing project source"
            if !project_source && !active { message="Tooling parser could not fully index an inactive dependency file" }
            else if !project_source { message="Tooling parser could not fully index a dependency file" }
            else if !active { message="Tooling parser could not fully index inactive project source" }
            append(&s.catalog.diagnostics,Diagnostic{message=message,source=Source_Location{file=file.fullpath},warning=!project_source || !active})
        }
        build.first_entry=len(s.catalog.entries)
        if record!=nil {
            for recorded,i in record.entries {
                entry:=recorded; entry.file=file
                if task.syntax_ready {
                    syntax:=task.syntax[i]; entry.body=syntax.body; entry.value=syntax.value; entry.declared_type=syntax.declared_type
                    entry.foreign_pending=syntax.foreign_pending
                }
                append(&s.catalog.entries,entry)
            }
        } else {
            for decl in file.decls { index_declaration(s,file,decl) }
            if project_source { index_catalog_literals(s.catalog,file,build.first_entry) }
            build.has_package_decl=file.pkg_decl!=nil; build.package_source=location(file.pkg_decl)
            if file.pkg_decl!=nil { build.package_documentation=comments_text(file.pkg_decl.docs) }
            for imp in file.imports {
                quoted:=imp.relpath.text; import_path,unquote_ok:=strconv_unquote(quoted); if !unquote_ok { import_path=strings.trim(quoted,"\"") }
                append(&build.imports,Index_Import{name=imp.name.text,path=import_path,source=location(imp)})
            }
        }
        build.decl_end=len(s.catalog.entries)
        imports:=build.imports[:]; if record!=nil { imports=record.imports }
        explicit_test:=task.test_tag || source_test_filename(file.fullpath)
        for imp in imports {
            dest:=import_destination(s.config,path,imp.path)
            if project_source && file_is_active && !explicit_test && source_test_directory(dest,root) {
                if test_directory && !s.catalog.test_scope.production_imports[path] {
                    targets:=s.pending_test_imports[path]; append(&targets,dest); s.pending_test_imports[path]=targets
                } else { catalog_mark_production_import(s,dest) }
            }
            alias:=import_effective_alias(imp.name,imp.path)
            append(&s.bindings,Import_Binding{file=file.fullpath,alias=alias,path=dest})
            s.binding_paths[cat(file.fullpath,"::",alias)]=dest
            key:=cat(path,"::import:",alias)
            append(&s.catalog.entries,Catalog_Entry{key=key,name=alias,package_name=file.pkg_name,package_path=path,kind=.Import,signature=imp.path,source=imp.source,active=file_is_active,file=file})
            append(&s.catalog.relations,Relation{from_key=cat(path,"::package"),to_key=cat(dest,"::package"),label=imp.path,kind=.Import,unresolved=dest=="" || !index_path_exists(s,dest),source=imp.source})
            if dest!="" && file_is_active && s.explicit_packages[path] { append(&s.pending,dest) }
        }
        test_file:=test_directory || explicit_test
        for &entry in s.catalog.entries[build.first_entry:] { entry.project_source=project_source; entry.test_file=test_file }
        append(&s.builds,build)
    }
    if skipped_tag && package_file==nil { s.excluded_packages[cat(path,"::package")]=true; return }
    if pkg.found {
        entry:=Catalog_Entry{key=cat(path,"::package"),name=filepath.base(path),package_path=path,kind=.Package}
        entry.signature,_=relative_path(s.catalog.root,path)
        if package_file!=nil {
            build:=&s.builds[package_build]
            has_decl,source,documentation:=build.has_package_decl,build.package_source,build.package_documentation
            if build.record!=nil { has_decl,source,documentation=build.record.has_package_decl,build.record.package_source,build.record.package_documentation }
            entry.package_name=package_file.pkg_name; if entry.package_name!="" { entry.name=entry.package_name }
            entry.source=source; entry.file=package_file; entry.active=index_file_facts(s,package_file).active
            if has_decl { entry.documentation=documentation }
        }
        entry.project_source=project_source; entry.test_file=test_directory || explicit_test_file(entry.source.file,s.catalog.test_scope)
        append(&s.catalog.entries,entry)
    }
}
// Lexical names bound inside the declaration being walked. Scopes record a mark
// into the undo log and pop back to it, instead of copying the visible names.
Reference_Locals :: struct { counts:map[string]int, log:[dynamic]string }
Reference_Visitor :: struct { state:^Index_State,entry:^Catalog_Entry,locals:^Reference_Locals,relations:^[dynamic]Relation,queries:^[dynamic]string,conditional,nested_procedure:bool }
// Look up a referenced key, recording it so the index cache can tell when its answer changes.
reference_target :: proc(data:^Reference_Visitor,key:string) -> ^Catalog_Entry { if data.queries!=nil { append(data.queries,key) }; return indexed_entry(data.state,key) }
reference_local :: proc(data:^Reference_Visitor,name:string) -> bool { return data.locals!=nil && data.locals.counts[name]>0 }
bind_reference_local :: proc(data:^Reference_Visitor,name:string) { data.locals.counts[name]+=1; append(&data.locals.log,name) }
reference_scope_mark :: proc(data:^Reference_Visitor) -> int { return len(data.locals.log) }
reference_scope_pop :: proc(data:^Reference_Visitor,mark:int) {
    for i:=len(data.locals.log)-1; i>=mark; i-=1 {
        name:=data.locals.log[i]; count:=data.locals.counts[name]-1
        if count>0 { data.locals.counts[name]=count } else { delete_key(&data.locals.counts,name) }
    }
    resize(&data.locals.log,mark)
}
reference_key :: proc(data:^Reference_Visitor,expr:^ast.Expr) -> (key:string,indirect:bool) {
    if expr==nil { return "",true }
    if paren,ok:=expr.derived.(^ast.Paren_Expr); ok { return reference_key(data,paren.expr) }
    name:=name_of(expr)
    if name!="" { return cat(data.entry.package_path,"::",name),reference_local(data,name) }
    if selector,ok:=expr.derived.(^ast.Selector_Expr); ok {
        alias:=name_of(selector.expr)
        path,bound:=data.state.binding_paths[cat(data.entry.file.fullpath,"::",alias)]
        if bound && !reference_local(data,alias) { return cat(path,"::",selector.field.name),false }
    }
    return "",true
}
indexed_entry :: proc(s:^Index_State,key:string) -> ^Catalog_Entry {
    index,exists:=s.symbol_indices[key]; if !exists { return nil }; return &s.catalog.entries[index]
}
builtin_reference :: proc(name:string) -> bool {
    for word in ([]string{"len","cap","make","new","new_clone","free","free_all","delete","append","append_elem","append_elems","reserve","resize","clear","pop","ordered_remove","unordered_remove","copy","slice","slice_ptr","slice_to_bytes","slice_from_ptr","swizzle","complex","real","imag","quaternion","jmag","kmag","conj","min","max","abs","clamp","type_of","typeid_of","size_of","align_of","offset_of","offset_of_member","assert","panic","unreachable","soa_zip","soa_unzip","expand_to_tuple","i8","i16","i32","i64","i128","int","u8","u16","u32","u64","u128","uint","uintptr","f16","f32","f64","complex32","complex64","complex128","quaternion64","quaternion128","quaternion256","bool","b8","b16","b32","b64","string","cstring","rune","byte","rawptr","typeid","any"}) { if word==name { return true } }
    return false
}
add_reference :: proc(data:^Reference_Visitor,key,label:string,node:^ast.Node,kind:Relation_Kind,unresolved:=false) {
    target:=reference_target(data,key)
    append(data.relations,Relation{from_key=data.entry.key,to_key=key,label=label,kind=kind,unresolved=unresolved || target!=nil && (!target.active || data.state.symbol_counts[key]!=1),conditional=data.conditional || target!=nil && target.conditional,source=location(node),nested_procedure=data.nested_procedure})
}
walk_reference :: proc(data:^Reference_Visitor,node:^ast.Node) { if node!=nil { v:=ast.Visitor{visit=reference_visit,data=data}; ast.walk(&v,node) } }
scoped_reference :: proc(data:^Reference_Visitor,node:^ast.Node) {
    mark:=reference_scope_mark(data); defer reference_scope_pop(data,mark)
    walk_reference(data,node)
}
reference_visit :: proc(v:^ast.Visitor,node:^ast.Node) -> ^ast.Visitor {
    if node==nil { return nil }; data:=(^Reference_Visitor)(v.data)
    #partial switch n in node.derived {
    case ^ast.Comment_Group,^ast.Implicit_Selector_Expr,^ast.Branch_Stmt: return nil
    case ^ast.Block_Stmt:
        mark:=reference_scope_mark(data); defer reference_scope_pop(data,mark)
        for stmt in n.stmts { walk_reference(data,stmt) }; return nil
    case ^ast.Value_Decl:
        for name in n.names { bind_reference_local(data,name_of(name)) }
        walk_reference(data,n.type); for value in n.values { walk_reference(data,value) }; return nil
    case ^ast.Field:
        walk_reference(data,n.type); walk_reference(data,n.default_value); return nil
    case ^ast.Field_Value:
        if name_of(n.field)=="" { walk_reference(data,n.field) }; walk_reference(data,n.value); return nil
    case ^ast.Proc_Lit:
        mark:=reference_scope_mark(data); defer reference_scope_pop(data,mark)
        child:=data^; child.nested_procedure=node!=data.entry.value
        if child.nested_procedure && data.entry.project_source {
            if literal:=indexed_entry(data.state,catalog_literal_key(data.entry.file,node)); literal!=nil {
                child.entry=literal; child.nested_procedure=false
            }
        }
        for list in ([]^ast.Field_List{n.type.params,n.type.results}) { if list!=nil { for field in list.list { for name in field.names { bind_reference_local(&child,name_of(name)) } } } }
        walk_reference(&child,n.type); walk_reference(&child,n.body); for clause in n.where_clauses { walk_reference(&child,clause) }; return nil
    case ^ast.If_Stmt:
        mark:=reference_scope_mark(data); defer reference_scope_pop(data,mark)
        walk_reference(data,n.init); walk_reference(data,n.cond); scoped_reference(data,n.body); scoped_reference(data,n.else_stmt); return nil
    case ^ast.For_Stmt:
        mark:=reference_scope_mark(data); defer reference_scope_pop(data,mark)
        walk_reference(data,n.init); walk_reference(data,n.cond); walk_reference(data,n.post); walk_reference(data,n.body); return nil
    case ^ast.Range_Stmt:
        mark:=reference_scope_mark(data); defer reference_scope_pop(data,mark)
        walk_reference(data,n.init); walk_reference(data,n.expr); for name in n.vals { bind_reference_local(data,name_of(name)) }; walk_reference(data,n.body); return nil
    case ^ast.Inline_Range_Stmt:
        mark:=reference_scope_mark(data); defer reference_scope_pop(data,mark)
        walk_reference(data,n.expr); bind_reference_local(data,name_of(n.val0)); bind_reference_local(data,name_of(n.val1)); walk_reference(data,n.body); return nil
    case ^ast.Switch_Stmt:
        mark:=reference_scope_mark(data); defer reference_scope_pop(data,mark)
        walk_reference(data,n.init); walk_reference(data,n.cond); walk_reference(data,n.body); return nil
    case ^ast.Case_Clause:
        mark:=reference_scope_mark(data); defer reference_scope_pop(data,mark)
        for expr in n.list { walk_reference(data,expr) }; for stmt in n.body { walk_reference(data,stmt) }; return nil
    case ^ast.When_Stmt:
        child:=data^; child.conditional=true; walk_reference(&child,n.cond); scoped_reference(&child,n.body); scoped_reference(&child,n.else_stmt); return nil
    case ^ast.Ternary_When_Expr:
        child:=data^; child.conditional=true; walk_reference(&child,n.cond); walk_reference(&child,n.x); walk_reference(&child,n.y); return nil
    case ^ast.Call_Expr:
        key,indirect:=reference_key(data,n.expr); label:=source_slice(data.entry.file,n.expr); target:=reference_target(data,key)
        if target!=nil && target.kind==.Type && !indirect { add_reference(data,key,label,n,.Type) }
        else if target==nil && !indirect && builtin_reference(name_of(n.expr)) { }
        else {
            if indirect { key=cat(data.entry.key,"::indirect:",label) }
            unresolved:=indirect || target==nil || target.kind!=.Procedure && target.kind!=.Foreign
            add_reference(data,key,label,n,.Call,unresolved)
            if target!=nil && (target.kind==.Global || target.kind==.Constant) { add_reference(data,target.key,label,n,.Data) }
        }
        // A field call can also access a package-level global. Its field is not a global name.
        if selector,ok:=n.expr.derived.(^ast.Selector_Expr); ok && indirect { walk_reference(data,selector.expr) }
        for arg in n.args { walk_reference(data,arg) }; return nil
    case ^ast.Selector_Expr:
        key,indirect:=reference_key(data,n)
        if !indirect { if target:=reference_target(data,key); target!=nil {
            kind:=Relation_Kind.Data; if target.kind==.Type { kind=.Type }; add_reference(data,key,source_slice(data.entry.file,n),n,kind)
        }; return nil }
        walk_reference(data,n.expr); return nil
    case ^ast.Ident:
        if reference_local(data,n.name) { return nil }; key:=cat(data.entry.package_path,"::",n.name)
        if target:=reference_target(data,key); target!=nil {
            if target.kind==.Type { add_reference(data,key,n.name,n,.Type) }
            else if target.kind==.Global || target.kind==.Constant || target.kind==.Procedure || target.kind==.Overload || target.kind==.Foreign { add_reference(data,key,n.name,n,.Data) }
        }; return nil
    }
    return v
}
catalog_skip_directory :: proc(name:string) -> bool {
    for ignored in ([]string{".git",".odviser","build","dist",".cache",".deps",".tmp","node_modules",".venv","venv","__pycache__",".pytest_cache",".mypy_cache",".ruff_cache"}) { if name==ignored { return true } }
    return false
}
source_test_filename :: proc(path:string) -> bool {
    name:=filepath.base(path)
    if strings.has_suffix(name,"_test.odin") || strings.contains(name,"_test_") { return true }
    return strings.has_suffix(filepath.stem(name),"_test") &&
           (asm_source_path(name) || ld_source_path(name) || strings.has_suffix(name,".c") || c_header_name(name))
}

Catalog_Test_Scope :: struct { production_imports,tagged_files:map[string]bool }

// Odin file tags precede the package declaration. Scan the same header for
// fresh and cached files, including cache placeholders without syntax yet.
source_has_test_tag :: proc(src:string) -> bool {
    lexer:tokenizer.Tokenizer
    tokenizer.init(&lexer,src,"",nil)
    for {
        tok:=tokenizer.scan(&lexer)
        #partial switch tok.kind {
        case .Comment: continue
        case .File_Tag: if strings.has_prefix(strings.trim_space(tok.text[2:]),"test") { return true }
        case: return false
        }
    }
}

explicit_test_file :: proc(path:string,scope:Catalog_Test_Scope) -> bool {
    return source_test_filename(path) || len(scope.tagged_files)>0 && scope.tagged_files[replace_text(path,"\\","/")]
}

source_test_directory :: proc(path,root:string) -> bool {
    if root!="" && strings.has_prefix(path,root) && len(path)>len(root) && path[len(root)]=='/' {
        relative:=path[len(root)+1:]
        for segment in strings.split(relative,"/",context.temp_allocator) { if segment=="test" || segment=="tests" || segment=="fixtures" { return true } }
    }
    return false
}

source_is_test :: proc(path,root:string,scope:=Catalog_Test_Scope{},directory:=false) -> bool {
    if !directory && explicit_test_file(path,scope) { return true }
    pkg:=replace_text(path,"\\","/")
    if !directory {
        slash:=strings.last_index_byte(pkg,'/'); if slash<0 { return false }
        pkg=pkg[:slash]
    }
    return source_test_directory(pkg,root) && !scope.production_imports[pkg]
}

// Imports can be indexed before their importers. Follow previously seen edges
// when a conventional test package is first reached from production code.
catalog_mark_production_import :: proc(s:^Index_State,path:string) {
    if s.catalog.test_scope.production_imports[path] { return }
    work:=[dynamic]string{}; defer delete(work)
    append(&work,path)
    for i:=0; i<len(work); i+=1 {
        pkg:=work[i]
        if s.catalog.test_scope.production_imports[pkg] || git_ignored(s.catalog.git_ignore,pkg) || analysis_path_exclusion(s.config.exclusions.paths,pkg)!=.None { continue }
        s.catalog.test_scope.production_imports[pkg]=true
        append(&work,..s.pending_test_imports[pkg][:])
        if s.config.exclusions.tests {
            // Discovery may have skipped this directory. Load just the
            // imported package, retaining path and filename exclusions.
            delete_key(&s.seen,pkg)
            s.explicit_packages[pkg]=true
            delete_key(&s.path_exists,pkg)
        }
    }
}
// A non-nil job lets stop_job end indexing early; the result then has cancelled set.
// cache_path, when set, names an index cache to reuse unchanged files from and to
// update afterwards; see index_cache.odin.
build_catalog :: proc(root:string,config:^Config,job:^Job=nil,cache_path:="") -> Catalog {
    c:Catalog; build_catalog_into(&c,root,config,job,cache_path,nil); return c
}
// Syntax for files reused from the index cache, parsed after the catalog was published.
Catalog_Syntax_File :: struct { target,parsed:^ast.File, first_entry:int, syntax:[]Entry_Syntax }
Catalog_Syntax :: struct { files:[dynamic]Catalog_Syntax_File, stale:bool }
// Fill the placeholder files and entries of a catalog from parsed syntax. For a
// published catalog only the editor thread, which owns its readers, may call this.
attach_syntax_file :: proc(c:^Catalog,item:Catalog_Syntax_File) {
    item.target^=item.parsed^
    for value,i in item.syntax {
        entry:=&c.entries[item.first_entry+i]
        entry.body=value.body; entry.value=value.value; entry.declared_type=value.declared_type; entry.foreign_pending=value.foreign_pending
    }
}
apply_catalog_syntax :: proc(c:^Catalog,syntax:^Catalog_Syntax) {
    for item in syntax.files { attach_syntax_file(c,item) }
    c.syntax_pending=false
}
// Publish when declarations and relationships are complete. An editor store
// supplies retained trees and leaves other cached files available on demand.
// Standalone jobs return a deferred batch, synchronous callers get complete
// syntax, and read-only CLI inspection needs only the catalog.
build_catalog_into :: proc(c:^Catalog,root:string,config:^Config,job:^Job,cache_path:string,deferred:^Catalog_Syntax,inspect_only:=false,ignore_cache:=false) {
    bench_begin:=bench_now(); defer bench_end(.catalog,bench_begin)
    resolved:=resolved_config(root,config^); config:=&resolved
    c^=Catalog{root=canonical_path(root),build_target=config.target,build_defines=config.defines[:]}; s:=Index_State{catalog=c,config=config,seen=make(map[string]bool),explicit_packages=make(map[string]bool),binding_paths=make(map[string]string),job=job}
    if job!=nil {
        c.git_ignore=job.git_ignore
        c.syntax_store=job.syntax_store
        s.guard=&job.source_guard
    }
    signature:=index_cache_signature(c.root,config)
    c.analysis_settings=resolved
    c.analysis_configuration=analysis_signature(signature,config)
    write_cache:=cache_path!="" && !inspect_only && (job==nil || !job.read_only_cache)
    s.record_queries=write_cache
    if cache_path!="" && !ignore_cache {
        index_stage(job,.Load_Cache)
        bt_index_load:=bench_now()
        s.cache=load_index_cache(cache_path,signature)
        bench_end(.index_load,bt_index_load)
    }
    append(&c.directories,c.root)
    index_stage(job,.Discover)
    bt_discovery:=bench_now()
    wave:=discover_catalog_packages(&s)
    bench_end(.discovery,bt_discovery)
    file_stage:=Index_Stage.Source_Files
    for len(wave)>0 {
        bt_parse_waves:=bench_now()
        parse_catalog_wave(&s,wave[:],file_stage); if index_cancelled(&s) { return }
        bench_end(.parse_waves,bt_parse_waves)
        index_stage(job,.Packages,len(wave))
        entry_capacity:=len(c.entries)
        for &pkg in wave {
            entry_capacity+=1
            for &file in pkg.files {
                if file.record!=nil { entry_capacity+=len(file.record.entries)+len(file.record.imports) }
                else if file.file!=nil { entry_capacity+=len(file.file.decls)+len(file.file.imports) }
            }
        }
        reserve(&c.entries,entry_capacity)
        for &pkg in wave { index_catalog_package(&s,&pkg); if index_cancelled(&s) { return }; index_advance(job) }
        clear(&wave)
        file_stage=.Imported_Files
        index_stage(job,.Discover)
        for path in s.pending {
            if s.seen[path] { continue }; s.seen[path]=true
            pkg:=analysis_catalog_directory(&s,path,nil)
            if !pkg.excluded { append(&c.imported_directories,path) }
            if pkg.found { append(&wave,pkg) }
        }
        clear(&s.pending)
    }
    if index_cancelled(&s) { return }
    if len(c.test_scope.production_imports)>0 {
        for &entry in c.entries {
            if entry.test_file && c.test_scope.production_imports[entry.package_path] { entry.test_file=explicit_test_file(entry.source.file,c.test_scope) }
        }
        kept:=0
        for row in c.excluded {
            if row.reason==.Tests && row.directory && c.test_scope.production_imports[row.path] { continue }
            c.excluded[kept]=row; kept+=1
        }
        resize(&c.excluded,kept)
    }
    if len(s.excluded_packages)>0 {
        for &rel in c.relations {
            if rel.kind==.Import && s.excluded_packages[rel.to_key] { rel.unresolved=true }
        }
    }
    index_stage(job,.Resolve)
    changed:=index_cache_changed(&s)
    if changed {
        if !resolve_index_references(&s) {
            if !index_cancelled(&s) { build_catalog_into(c,root,config,job,cache_path,deferred,inspect_only,ignore_cache=true) }
            return
        }
    } else {
        index_stage(job,.Restore,len(s.builds))
        total:=len(c.relations)
        for &build in s.builds { total+=len(build.record.relations) }
        reserve(&c.relations,total)
        for &build in s.builds {
            for info,i in build.record.infos { if info.resolved_alias {
                entry:=&c.entries[build.first_entry+i]; entry.kind=.Type; entry.members=info.alias_members
            } }
            append(&c.relations,..build.record.relations)
            index_advance(job)
        }
    }
    remaining:[dynamic]int
    for build,b in s.builds { if !build.syntax { append(&remaining,b) } }
    c.syntax_pending=len(remaining)>0
    if inspect_only { return } // The CLI only prints declarations and relation counts.
    if c.syntax_store!=nil {
        prune_syntax_store(c.syntax_store,c.sources[:])
        for b in remaining {
            build:=&s.builds[b]; file:=build.file
            c.pending_syntax[file]={file,file.fullpath,file.src,build.source.hash,build.first_entry,build.decl_end-build.first_entry}
        }
    }
    // Build the shared lookups before publishing so source and graph
    // navigation can use them on their very first frame.
    c.navigation=catalog_navigation(c)
    if job!=nil && job.index_c {
        index_editor_c_sources(c,job)
        if index_cancelled(&s) { return }
    }
    // Discover script assignments before resolving assembly externs. ENTRY
    // references in turn need the completed assembly label index.
    if len(s.ld_files)>0 {
        index_editor_ld_sources(c,s.ld_files[:],job)
        if index_cancelled(&s) { return }
    }
    if len(s.asm_files)>0 {
        index_editor_asm_sources(c,s.asm_files[:],job)
        if index_cancelled(&s) { return }
    }
    if c.ld_index!=nil {
        resolve_ld_sources(c,job)
        if index_cancelled(&s) { return }
    }
    if deferred!=nil && job!=nil {
        s.published=true
        sync.mutex_lock(&job.mutex); job.preview_ready=true; sync.mutex_unlock(&job.mutex)
    }
    if changed && write_cache {
        index_stage(job,.Save)
        bt_index_save:=bench_now()
        err:=save_index_cache(&s,cache_path,signature)
        bench_end(.index_save,bt_index_save)
        if job!=nil { job.cache_error=err }
    }
    if c.syntax_store!=nil { return }
    if len(remaining)>0 && deferred!=nil {
        if index_cancelled(&s) { return }
        parse_index_syntax(&s,remaining[:],deferred); if index_cancelled(&s) { return }
        // A stale result tells the editor to bypass this snapshot on its next job.
    } else if len(remaining)>0 {
        late:Catalog_Syntax
        parse_index_syntax(&s,remaining[:],&late); if index_cancelled(&s) { return }
        if late.stale { build_catalog_into(c,root,config,job,cache_path,deferred,inspect_only,ignore_cache=true); return }
        apply_catalog_syntax(c,&late)
    }
}

resolve_index_references :: proc(s:^Index_State) -> bool {
    c:=s.catalog
    prepare_index_entries(s)
    s.symbol_counts=make(map[string]int,len(c.entries)); s.symbol_indices=make(map[string]int,len(c.entries))
    for entry,i in c.entries {
        if entry.active { s.symbol_counts[entry.key]+=1 }
        previous,exists:=s.symbol_indices[entry.key]; if !exists || !c.entries[previous].active && entry.active { s.symbol_indices[entry.key]=i }
    }
    // Resolve simple type aliases after every declaration has been indexed.
    for pass:=0;pass<len(c.entries);pass+=1 { changed:=false
        for &entry,i in c.entries { if entry.kind==.Constant && index_alias_is_type(s,&s.infos[i]) { entry.kind=.Type; entry.members=s.infos[i].alias_members; changed=true } }
        if !changed { break }
    }
    // A cached file whose references would now resolve differently is parsed again
    // and its references are walked again.
    // When every file came from the cache unchanged, the symbol table is the one the
    // records were made against, so no lookup can have changed.
    affected:[dynamic]int
    if s.cache!=nil { for &build,b in s.builds {
        if build.record==nil { continue }
        for query in build.record.queries { if index_key_signature(s,query.key)!=query.signature { append(&affected,b); break } }
    } }
    missing:=make([dynamic]int,0,len(affected))
    for b in affected { if !s.builds[b].syntax { append(&missing,b) } }
    early:Catalog_Syntax
    parse_index_syntax(s,missing[:],&early); if index_cancelled(s) { return false }
    if early.stale { return false }
    apply_catalog_syntax(c,&early)
    for b in affected { s.builds[b].syntax=true; s.builds[b].walk=true }
    index_references(s); if index_cancelled(s) { return false }
    return true
}
index_cache_changed :: proc(s:^Index_State) -> bool {
    if s.cache==nil || len(s.cache.files)!=len(s.builds) { return true }
    order:u64
    for &build in s.builds {
        if build.record==nil { return true }
        order=index_order_append(order,build.source.path)
    }
    return order!=s.cache.file_order
}
// Infos for declaration entries, from cache records or from the syntax just indexed.
prepare_index_entries :: proc(s:^Index_State) {
    c:=s.catalog; n:=len(c.entries)
    s.infos=make([]Index_Entry_Info,n)
    for &build in s.builds {
        if build.record!=nil {
            copy(s.infos[build.first_entry:build.decl_end],build.record.infos)
            continue
        }
        for i in build.first_entry..<build.decl_end {
            entry:=&c.entries[i]; info:=&s.infos[i]
            info.base_kind=entry.kind; info.base_members=entry.members
            if entry.kind==.Constant && entry.value!=nil {
                data:=Reference_Visitor{state=s,entry=entry}
                info.alias_candidate=true; info.alias_key,info.alias_indirect=reference_key(&data,entry.value)
                info.alias_name=name_of(entry.value); info.alias_members=source_slice(entry.file,entry.value)
            }
        }
    }
}
// The type-alias test once applied to the declaration's value expression, from its recorded resolution.
index_alias_is_type :: proc(s:^Index_State,info:^Index_Entry_Info) -> bool {
    if !info.alias_candidate || info.alias_indirect { return false }
    if target:=indexed_entry(s,info.alias_key); target!=nil { return target.kind==.Type }
    for builtin in ([]string{"i8","i16","i32","i64","i128","int","u8","u16","u32","u64","u128","uint","uintptr","f16","f32","f64","bool","string","cstring","rune","byte","rawptr","typeid","any"}) { if info.alias_name==builtin { return true } }
    return false
}
Index_Syntax_Tasks :: struct { s:^Index_State, builds,order:[]int, results:[]Catalog_Syntax_File, located:[]bool }
// Parse the given cached files from their recorded source text and locate the syntax
// of their entries. Results are only collected; the caller decides when to apply them.
parse_index_syntax :: proc(s:^Index_State,builds:[]int,out:^Catalog_Syntax) {
    if len(builds)==0 { return }
    index_stage(s.job,.Syntax,len(builds))
    tasks:=Index_Syntax_Tasks{s=s,builds=builds,results=make([]Catalog_Syntax_File,len(builds)),located=make([]bool,len(builds))}
    order:=make([]int,len(builds))
    for &slot,i in order { slot=i }
    slice.sort_by_with_data(order,proc(a,b:int,data:rawptr)->bool {
        t:=(^Index_Syntax_Tasks)(data)
        return t.s.builds[t.builds[a]].source.size>t.s.builds[t.builds[b]].source.size
    },&tasks)
    tasks.order=order
    run_parallel_index(s,len(builds),&tasks,proc(data:rawptr,index:int) {
        tasks:=(^Index_Syntax_Tasks)(data); index:=tasks.order[index]; build:=&tasks.s.builds[tasks.builds[index]]
        parsed:^ast.File
        if store:=tasks.s.catalog.syntax_store; store!=nil {
            parsed=store_parsed_syntax(store,build.file.fullpath,build.file.src,build.source.hash).file
        } else { parsed,_=parse_catalog_source(build.file.fullpath,build.file.src) }
        result:=Catalog_Syntax_File{target=build.file,parsed=parsed,first_entry=build.first_entry,syntax=make([]Entry_Syntax,build.decl_end-build.first_entry)}
        tasks.located[index]=locate_declaration_syntax(parsed,tasks.s.catalog.entries[build.first_entry:build.decl_end],result.syntax)
        tasks.results[index]=result
        index_advance(tasks.s.job)
    })
    if index_cancelled(s) { return }
    for result,i in tasks.results { if !tasks.located[i] { out.stale=true }; append(&out.files,result) }
}
// Keys looked up while walking a declaration's references, recorded for the index cache.
index_entry_queries :: proc(s:^Index_State,build:^Index_File_Build,index:int) -> []string {
    chunk:=&s.reference_chunks[build.first_chunk+(index-build.first_entry)/CATALOG_REFERENCE_CHUNK]; span:=s.query_spans[index]
    return chunk.queries[span[0]:span[1]]
}
CATALOG_REFERENCE_CHUNK :: 256
// Contiguous entry ranges. Workers claim chunks in any order; their relations are
// concatenated in chunk order, matching a sequential walk exactly.
Reference_Chunk :: struct { first,last:int, relations:[dynamic]Relation, queries:[dynamic]string }
// Only files with new or invalidated references have work chunks.
index_reference_chunk :: proc(s:^Index_State,chunk:^Reference_Chunk,locals:^Reference_Locals) {
    c:=s.catalog
    for i in chunk.first..<chunk.last {
        entry:=&c.entries[i]
        before,queries:=len(chunk.relations),len(chunk.queries)
        if !entry.nested_literal && (entry.value!=nil || entry.declared_type!=nil) {
            data:=Reference_Visitor{state=s,entry=entry,locals=locals,relations=&chunk.relations,conditional=entry.conditional}
            if s.record_queries { data.queries=&chunk.queries }
            walk_reference(&data,entry.declared_type); walk_reference(&data,entry.value); clear(&locals.counts); clear(&locals.log)
        }
        s.infos[i].relation_count=len(chunk.relations)-before
        if s.record_queries { s.query_spans[i]={queries,len(chunk.queries)} }
    }
}
index_references :: proc(s:^Index_State) {
    c:=s.catalog
    if s.record_queries { s.query_spans=make([][2]int,len(c.entries)) }
    total:=len(c.relations)
    declarations:=0
    for &build in s.builds {
        if !build.walk { total+=len(build.record.relations); continue }
        declarations+=build.decl_end-build.first_entry
        build.first_chunk=len(s.reference_chunks)
        for first:=build.first_entry; first<build.decl_end; first+=CATALOG_REFERENCE_CHUNK {
            append(&s.reference_chunks,Reference_Chunk{first=first,last=min(first+CATALOG_REFERENCE_CHUNK,build.decl_end)})
        }
        build.chunk_end=len(s.reference_chunks)
    }
    index_stage(s.job,.References,declarations)
    run_parallel_index(s,len(s.reference_chunks),s,proc(data:rawptr,index:int) {
        s:=(^Index_State)(data); locals:Reference_Locals
        chunk:=&s.reference_chunks[index]
        index_reference_chunk(s,chunk,&locals)
        index_advance(s.job,chunk.last-chunk.first)
    },min_parallel=2)
    if index_cancelled(s) { return }
    for chunk in s.reference_chunks { total+=len(chunk.relations) }
    reserve(&c.relations,total)
    for &build in s.builds {
        if !build.walk { append(&c.relations,..build.record.relations); continue }
        for &chunk in s.reference_chunks[build.first_chunk:build.chunk_end] { append(&c.relations,..chunk.relations[:]) }
    }
}
identifier_in_text :: proc(text,name:string) -> bool {
    start:=-1
    for c,i in text {
        ident:=c=='_' || c>='a'&&c<='z' || c>='A'&&c<='Z' || c>='0'&&c<='9'
        if ident && start<0 { start=i }; if !ident && start>=0 { if text[start:i]==name { return true }; start=-1 }
    }; return start>=0 && text[start:]==name
}
qualified_identifier_in_text :: proc(text,name:string) -> bool {
    at:=0
    for at<len(text) { found:=strings.index(text[at:],name); if found<0 { return false }; start:=at+found; end:=start+len(name)
        left:=start==0 || !(text[start-1]=='_' || text[start-1]>='a'&&text[start-1]<='z' || text[start-1]>='A'&&text[start-1]<='Z' || text[start-1]>='0'&&text[start-1]<='9')
        right:=end==len(text) || !(text[end]=='_' || text[end]>='a'&&text[end]<='z' || text[end]>='A'&&text[end]<='Z' || text[end]>='0'&&text[end]<='9')
        if left && right { return true }; at=end
    }; return false
}
catalog_entry :: proc(c:^Catalog,key:string) -> ^Catalog_Entry { for &entry in c.entries { if entry.key==key { return &entry } }; return nil }
// Navigation and body projection require an unambiguous declaration for the
// selected build target. Entry order cannot select an inactive platform variant.
unique_active_catalog_entry :: proc(c:^Catalog,key:string) -> ^Catalog_Entry {
    if c==nil || key=="" { return nil }
    if c.navigation.active!=nil { return c.navigation.active[key] }
    result:^Catalog_Entry
    for &entry in c.entries {
        if entry.key!=key || !entry.active || entry.conditional { continue }
        if result!=nil { return nil }; result=&entry
    }; return result
}
qualified_parameters :: proc(c:^Catalog,entry:^Catalog_Entry,alias:string,params:[]Parameter) -> [dynamic]Parameter {
    result:[dynamic]Parameter
    for param in params { item:=param; text:=param.type_name; b:strings.Builder; start:=-1
        for i:=0;i<=len(text);i+=1 {
            ident:=i<len(text) && (text[i]=='_' || text[i]>='a'&&text[i]<='z' || text[i]>='A'&&text[i]<='Z' || text[i]>='0'&&text[i]<='9')
            if ident { if start<0 { start=i }; continue }
            if start>=0 { word:=text[start:i]; qualify:=false
                if alias!="" && (start==0 || text[start-1]!='.') {
                    if c.navigation.active!=nil { qualify=c.navigation.types[{entry.package_path,word}] }
                    else { for candidate in c.entries { if candidate.kind==.Type && candidate.package_path==entry.package_path && candidate.name==word { qualify=true; break } } }
                }
                if qualify { strings.write_string(&b,cat(alias,".")) }; strings.write_string(&b,word); start=-1
            }; if i<len(text) { strings.write_byte(&b,text[i]) }
        }; item.type_name=strings.to_string(b); append(&result,item)
    }; return result
}
Projection_Options :: struct {
    include_dependencies,include_tests,include_inactive:bool,
    depth:int,
    relationship_filters:Maybe(Relationship_Filter),
}
MAX_RELATION_DEPTH :: 8
RELATION_COLUMN_COUNT :: 2*MAX_RELATION_DEPTH+1
relation_socket_name :: proc(kind:Relation_Kind) -> string {
    switch kind { case .Import:return "imports"; case .Call:return "calls"; case .Type:return "types"; case .Data:return "uses" }; return "out"
}
projection_entry_visible :: proc(c:^Catalog,entry:^Catalog_Entry,options:Projection_Options) -> bool {
    return (options.include_dependencies || entry.project_source || c.root=="") && (options.include_tests || !entry.test_file) && (options.include_inactive || entry.active)
}
projection_key_visible :: proc(c:^Catalog,entries:map[string]int,key:string,options:Projection_Options) -> bool {
    if index,exists:=entries[key]; exists {
        entry:=&c.entries[index]
        return projection_entry_visible(c,entry,options)
    }
    if options.include_dependencies || c.root=="" { return true }
    return strings.has_prefix(key,cat(c.root,"::")) || strings.has_prefix(key,cat(c.root,"/"))
}
projection_entry_kind :: proc(kind:Catalog_Kind,kinds:bit_set[Relation_Kind]) -> bool {
    switch kind {
    case .Package: return .Import in kinds
    case .Procedure,.Overload,.Foreign: return .Call in kinds
    case .Type: return .Type in kinds
    case .Global,.Constant: return .Data in kinds
    case .Import: return false
    }
    return false
}
relationship_projection :: proc(c:^Catalog,kind:Relation_Kind,focus_key:="",options:=Projection_Options{}) -> Graph {
    return project_relationships(c,{kind},focus_key,options)
}
overview_projection :: proc(c:^Catalog,focus_key:="",options:=Projection_Options{}) -> Graph {
    return project_relationships(c,{.Call,.Type,.Data},focus_key,options)
}
project_relationships :: proc(c:^Catalog,kinds:bit_set[Relation_Kind],focus_key:string,options:Projection_Options) -> Graph {
    p:=new_project(); id:=create_graph(&p,"Relationships",".","main"); g:=graph_by_id(&p,id)
    // A relationship graph has no authored procedure entry node.
    clear(&g.nodes); clear(&g.scopes); g.root_scope=0
    // nodes maps a key to its g.nodes index plus one (0 means absent), avoiding node_by_id scans per link.
    entries:=make(map[string]int); nodes:=make(map[string]int); chosen:=make(map[string]bool); distances:=make(map[string]int); source_activity:=make(map[string]bool)
    defer delete(entries); defer delete(nodes); defer delete(chosen); defer delete(distances); defer delete(source_activity)
    for entry,i in c.entries {
        previous,exists:=entries[entry.key]; if !exists || !c.entries[previous].active && entry.active { entries[entry.key]=i }
        if entry.file!=nil { source_activity[entry.file.fullpath]=entry.active }
    }
    eligible:[dynamic]int; defer delete(eligible)
    test_sources:=make(map[string]bool); defer delete(test_sources)
    filters,filtering:=options.relationship_filters.(Relationship_Filter)
    visible_kinds:=kinds
    if filtering {
        visible_kinds={}
        for kind in Relation_Kind { if relationship_category(kind) in filters { visible_kinds+={kind} } }
    }
    for rel,i in c.relations {
        if filtering {
            // Unresolved imports belong to the package map even when Uncertain is enabled.
            if rel.kind==.Import && .Import not_in filters { continue }
            if relationship_category(rel.kind,rel.unresolved || rel.conditional) not_in filters { continue }
        } else if rel.kind not_in kinds { continue }
        if !projection_key_visible(c,entries,rel.from_key,options) || !projection_key_visible(c,entries,rel.to_key,options) { continue }
        if !options.include_tests {
            // Relations share few source files; split each path once.
            test,known:=test_sources[rel.source.file]; if !known { test=source_is_test(rel.source.file,c.root,c.test_scope); test_sources[rel.source.file]=test }
            if test { continue }
        }
        if !options.include_inactive { if active,known:=source_activity[rel.source.file]; known && !active { continue } }
        append(&eligible,i)
    }
    if focus_key!="" {
        chosen[focus_key]=true; distances[focus_key]=0
        depth:=clamp(options.depth,1,MAX_RELATION_DEPTH)
        for hop:=1;hop<=depth;hop+=1 {
            frontier:=make([dynamic]string)
            for index in eligible { rel:=&c.relations[index]
                if chosen[rel.from_key] && distances[rel.from_key]<hop && !chosen[rel.to_key] { append(&frontier,rel.to_key) }
                if chosen[rel.to_key] && distances[rel.to_key]<hop && !chosen[rel.from_key] { append(&frontier,rel.from_key) }
            }
            for key in frontier { chosen[key]=true; distances[key]=hop }; delete(frontier)
        }
    } else {
        for entry in c.entries { if projection_entry_kind(entry.kind,visible_kinds) && projection_key_visible(c,entries,entry.key,options) { chosen[entry.key]=true } }
        for index in eligible { rel:=&c.relations[index]; chosen[rel.from_key]=true; chosen[rel.to_key]=true }
    }
    // Lay out known symbols in package blocks; focused views keep neighbors beside their focus.
    packages:=make(map[string]int); rows:=make(map[int]int); incoming_keys:=make(map[string]bool)
    defer delete(packages); defer delete(rows); defer delete(incoming_keys)
    if focus_key!="" { for index in eligible { rel:=&c.relations[index]; if rel.to_key==focus_key { incoming_keys[rel.from_key]=true } } }
    column_counts,column_widths:[RELATION_COLUMN_COUNT]int; column_offsets:[RELATION_COLUMN_COUNT]f32
    if focus_key!="" {
        for key in chosen { column:=distances[key]; if incoming_keys[key] { column= -column }; column_counts[column+MAX_RELATION_DEPTH]+=1 }
        for count,i in column_counts { width:=1; for width*width<count { width+=1 }; column_widths[i]=width }
        for side in ([]int{-1,1}) { offset:=RELATION_NODE_WIDTH+90; for hop:=1;hop<=MAX_RELATION_DEPTH;hop+=1 { index:=side*hop+MAX_RELATION_DEPTH; column_offsets[index]=f32(side)*offset; offset+=f32(column_widths[index])*(RELATION_NODE_WIDTH+60)+80 } }
    }
    compact:=visible_kinds=={.Import} && (!filtering || .Uncertain not_in filters)
    add_node :: proc(p:^Project,g:^Graph,c:^Catalog,key:string,entry:^Catalog_Entry,nodes:^map[string]int,packages:^map[string]int,rows:^map[int]int,incoming_keys:map[string]bool,distances:map[string]int,focus_key:string,compact:bool,column_widths:[RELATION_COLUMN_COUNT]int,column_offsets:[RELATION_COLUMN_COUNT]f32) {
        if nodes^[key]!=0 { return }
        package_path:=c.root; if entry!=nil { package_path=entry.package_path }
        column:int; position:Vec2
        if focus_key!="" {
            column=distances[key]; if incoming_keys[key] { column= -column }
            idx:=column+MAX_RELATION_DEPTH
            row:=rows^[column]; width:=max(1,column_widths[idx]); direction:=1; if column<0 { direction= -1 }
            position={column_offsets[idx]+f32(direction*(row%width))*(RELATION_NODE_WIDTH+60),f32(row/width)*150}; rows^[column]+=1
        } else if compact {
            row:=len(nodes^); position={f32(row%3)*(RELATION_NODE_WIDTH+60),f32(row/3)*150}
        } else {
            block,exists:=packages^[package_path]; if !exists { block=len(packages^); packages^[package_path]=block }
            row:=rows^[block]; pitch:=RELATION_NODE_WIDTH+60; position={f32(block)*(4*pitch+100)+f32(row%4)*pitch,f32(row/4)*150}; rows^[block]+=1
        }
        // Source nodes are appended last and create nothing else.
        _=create_node(p,g,.Source,0,position); slot:=len(g.nodes); n:=&g.nodes[slot-1]; n.name=key; n.callee=key; n.type_name="unresolved"; n.operation="Unresolved call"
        if entry!=nil { n.name=entry.name; n.value=entry.signature; n.source=entry.source; n.type_name=fmt.aprintf("%v",entry.kind); n.operation=n.type_name; n.import_alias=entry.package_name }
        else { marker:=strings.last_index(key,"::indirect:"); if marker>=0 { n.name=key[marker+len("::indirect:"):]; n.operation="Indirect call" } else if marker=strings.last_index(key,"::"); marker>=0 { n.name=key[marker+2:] } }
        add_socket(p,&n.inputs,"in","?"); nodes^[key]=slot
    }
    if focus_key!="" { entry:^Catalog_Entry; if index,exists:=entries[focus_key]; exists { entry=&c.entries[index] }; add_node(&p,g,c,focus_key,entry,&nodes,&packages,&rows,incoming_keys,distances,focus_key,compact,column_widths,column_offsets) }
    for &entry in c.entries { if chosen[entry.key] { add_node(&p,g,c,entry.key,&entry,&nodes,&packages,&rows,incoming_keys,distances,focus_key,compact,column_widths,column_offsets) } }
    // Node slots identify keys one-to-one, so they deduplicate links without formatting key text.
    Link_Key :: struct { from,to:int, kind:Relation_Kind }
    links:=make(map[Link_Key]int); defer delete(links)
    for index in eligible { rel:=&c.relations[index]; if !chosen[rel.from_key] || !chosen[rel.to_key] { continue }
        for key in ([2]string{rel.from_key,rel.to_key}) { if nodes[key]==0 { add_node(&p,g,c,key,nil,&nodes,&packages,&rows,incoming_keys,distances,focus_key,compact,column_widths,column_offsets) } }
        link_key:=Link_Key{nodes[rel.from_key],nodes[rel.to_key],rel.kind}
        if old,exists:=links[link_key]; exists { g.links[old].broken=g.links[old].broken || rel.unresolved || rel.conditional; continue }
        a,b:=&g.nodes[nodes[rel.from_key]-1],&g.nodes[nodes[rel.to_key]-1]; output:Id
        label:=relation_socket_name(rel.kind)
        for socket in a.outputs { if socket.name==label { output=socket.id; break } }; if output==0 { output=add_socket(&p,&a.outputs,label,"?") }
        links[link_key]=len(g.links); append(&g.links,Link{id=new_id(&p),from_node=a.id,from_socket=output,to_node=b.id,to_socket=b.inputs[0].id,broken=rel.unresolved || rel.conditional})
    }
    g.read_only=true; return g^
}
