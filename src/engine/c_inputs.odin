package engine

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"

// Paths in this optional configuration are relative to the project, not
// the process working directory. A database supplies its own working dirs.
C_Config :: struct {
    roots,headers,include_dirs,defines:[]string,
    standard,target,database:string,
    library_roots:map[string]string,
}
C_Compile_Command :: struct { directory,file,command:string, arguments:[]string }
C_Inputs :: struct {
    catalog:^Catalog,
    job:^Job,
    index:^C_Index,
    roots:[dynamic]string,
    files:map[string][]string,
    search:^C_Header_Search,
}

c_problem :: proc(index:^C_Index,file,message:string,warning:=false) {
    append(&index.diagnostics,Diagnostic{source={file=file},message=message,warning=warning})
    if !warning { index.incomplete=true }
}

c_source_allowed :: proc(inputs:^C_Inputs,path:string,directory:=false) -> bool {
    context.allocator=context.temp_allocator
    c:=inputs.catalog
    if !path_is_within(c.root,path) || validate_plain_path(path)!="" { return false }
    if source_exclusion(c.analysis_settings.exclusions,c.root,path,directory,c.test_scope)!=.None { return false }
    if c.analysis_settings.exclusions.tests && strings.has_suffix(filepath.stem(path),"_test") { return false }
    for root in inputs.roots { if path_is_within(root,path) { return true } }
    return false
}

// Only filter implicit entry points. Ignored generated headers may still
// be required by real sources, and explicit roots/databases take priority.
c_skip_ignored_units :: proc(inputs:^C_Inputs) {
    root:=inputs.catalog.root
    metadata:=join_path(root,".git")
    if len(inputs.files)==0 || !os.exists(metadata) || validate_plain_path(metadata)!="" { return }
    probes:=c_probes(inputs)
    // Let Git handle tracked exceptions, nested rules and negation. Avoid
    // optional index writes and repository-configured filesystem monitors.
    ignored:=c_probe(&probes,c_tool(&probes,"git"),{"--no-optional-locks","-c","core.fsmonitor=false",
        "-C",root,"ls-files","-z","--others","--ignored","--exclude-standard","--","*.c",":(exclude)build/"})
    for name in strings.split_iterator(&ignored,"\x00") {
        if name!="" { delete_key(&inputs.files,canonical_path(join_path(root,name))) }
    }
}

c_discover :: proc(inputs:^C_Inputs,root:string) {
    dirs:[dynamic]string; append(&dirs,root)
    for i:=0; i<len(dirs); i+=1 {
        if inputs.job!=nil && is_stopping(inputs.job) { return }
        path:=dirs[i]
        if !c_source_allowed(inputs,path,true) { continue }
        dir,err:=os.open(path)
        if err!=nil { c_problem(inputs.index,path,"Cannot open C source directory"); continue }
        defer os.close(dir)
        it:=os.read_directory_iterator_create(dir); defer os.read_directory_iterator_destroy(&it)
        for item in os.read_directory_iterator(&it) {
            if item.type==.Directory && item.name!="." && item.name!=".." && !catalog_skip_directory(item.name) {
                // An installation tree may hold conflicting headers for
                // several targets. Only probe the selected vcpkg triplet.
                if inputs.search!=nil && item.name=="vcpkg_installed" { continue }
                append(&dirs,join_path(path,item.name))
            } else if item.type==.Regular && strings.has_suffix(item.name,".c") {
                file:=canonical_path(join_path(path,item.name))
                if c_source_allowed(inputs,file) { inputs.files[file]=nil }
            } else if inputs.search!=nil && item.type==.Regular && c_header_name(item.name) {
                // Directory iterators reuse the name buffer. Keep the full
                // path so a missing <pkg/api.h> can match the entire suffix.
                file:=canonical_path(join_path(path,item.name))
                key:=c_header_key(filepath.base(file))
                paths:=inputs.search.local[key]
                append(&paths,file)
                inputs.search.local[key]=paths
            }
        }
        if _,failure:=os.read_directory_iterator_error(&it); failure!=nil { c_problem(inputs.index,path,"Cannot enumerate C sources") }
    }
}

// The 'command' variant needs tokenization only. No shell, substitutions,
// response file expansion, or execution of the compiler named in argv[0].
c_command_words :: proc(text:string) -> ([]string,bool) {
    words:[dynamic]string
    word:[dynamic]u8
    quote:u8
    started:=false
    for i:=0; i<len(text); i+=1 {
        ch:=text[i]
        if ch==0 { return nil,false }
        if quote==0 && (ch==' ' || ch=='\t' || ch=='\r' || ch=='\n') {
            if started { append(&words,string(word[:])); word=nil; started=false }
            continue
        }
        started=true
        if ch=='"' || ch=='\'' {
            if quote==0 { quote=ch; continue }
            if quote==ch { quote=0; continue }
        }
        if ch=='\\' && quote!='\'' && i+1<len(text) {
            next:=text[i+1]
            if next=='"' || next=='\\' || quote==0 && (next==' ' || next=='\'') {
                i+=1; ch=next
            }
        }
        append(&word,ch)
    }
    if started { append(&words,string(word[:])) }
    return words[:],quote==0
}

// Only reconstruct known parse arguments. In particular, never forward
// -Xclang, plugin paths, output options, or unrecognized driver arguments.
c_parse_options :: proc(index:^C_Index,file,dir:string,args:[]string) -> ([]string,bool) {
    options:[dynamic]string
    for i:=1; i<len(args); i+=1 {
        arg:=args[i]
        if arg=="" || strings.contains(arg,"\x00") { return nil,false }
        switch arg {
        case "-c","-MD","-MMD","-MP","-g","-fPIC","-fpic","-pipe": continue
        case "-o","-MF","-MT","-MQ": i+=1; continue
        case "-x":
            i+=1
            if i>=len(args) || args[i]!="c" { return nil,false }
            continue
        case "-m32","-m64","-ffreestanding","-fno-builtin","-nostdinc","-pthread","-funsigned-char","-fsigned-char":
            append(&options,arg); continue
        }
        if strings.has_prefix(arg,"-std=") || strings.has_prefix(arg,"--target=") { append(&options,arg); continue }
        if strings.has_prefix(arg,"-W") || strings.has_prefix(arg,"-O") { continue }
        if !strings.has_prefix(arg,"-") && !strings.has_prefix(arg,"@") && same_path(resolve_path(dir,arg),file) { continue }
        key:=""
        for prefix in ([]string{"-I","-iquote","-isystem","-D","-U","-target","--target"}) {
            if arg==prefix || !strings.contains(prefix,"target") && strings.has_prefix(arg,prefix) { key=prefix; break }
        }
        if key=="" {
            c_problem(index,file,fmt.aprintf("Unsupported compile argument %q",arg))
            return nil,false
        }
        value:=arg[len(key):]
        if value=="" { i+=1; if i>=len(args) { return nil,false }; value=args[i] }
        if value=="" || value[0]=='@' || value[0]=='-' || strings.contains(value,"\x00") { return nil,false }
        switch key {
        case "-D","-U": append(&options,cat(key,value))
        case "-target","--target": append(&options,cat("--target=",value))
        case: append(&options,key,resolve_path(dir,value))
        }
    }
    return options[:],len(args)>0
}

c_read_database :: proc(inputs:^C_Inputs,path:string) {
    root,index:=inputs.catalog.root,inputs.index
    if !path_is_within(root,path) || validate_plain_path(path)!="" || !os.is_file(path) {
        c_problem(index,path,"Compilation database must be a plain project file"); return
    }
    bytes,err:=os.read_entire_file(path,context.allocator)
    commands:[]C_Compile_Command
    if err!=nil || json.unmarshal(bytes,&commands)!=nil { c_problem(index,path,"Cannot read compilation database"); return }
    rejected:map[string]bool
    for cmd in commands {
        if !strings.has_suffix(cmd.file,".c") { continue }
        dir:=resolve_path(root,cmd.directory)
        file:=canonical_path(resolve_path(dir,cmd.file))
        if rejected[file] || !c_source_allowed(inputs,file) { continue }
        args:=cmd.arguments
        if len(args)==0 {
            words,ok:=c_command_words(cmd.command)
            if ok { args=words }
        }
        options,valid:=c_parse_options(index,file,dir,args)
        old,seen:=inputs.files[file]
        if !valid || seen && !slice.equal(old,options) {
            rejected[file]=true; delete_key(&inputs.files,file)
            c_problem(index,file,"Skipped conflicting build variants" if valid else "Skipped unsupported compile command")
            continue
        }
        inputs.files[file]=options
    }
}

// Clang's fixed flags format has one argument per line, including paths
// with spaces. Apply the same option allowlist as for per-file commands.
c_read_flags :: proc(inputs:^C_Inputs,path:string) -> ([]string,bool) {
    if validate_plain_path(path)!="" || !os.is_file(path) {
        c_problem(inputs.index,path,"Compiler flags must be a plain project file")
        return nil,false
    }
    data,err:=os.read_entire_file(path,context.allocator)
    if err!=nil { c_problem(inputs.index,path,"Cannot read compile_flags.txt"); return nil,false }
    args:[dynamic]string; append(&args,"clang")
    text:=string(data)
    for line in strings.split_lines_iterator(&text) {
        value:=strings.trim_space(line)
        if value!="" { append(&args,value) }
    }
    options,ok:=c_parse_options(inputs.index,path,inputs.catalog.root,args[:])
    if !ok { c_problem(inputs.index,path,"Skipped unsupported compile_flags.txt") }
    return options,ok
}

c_collect_inputs :: proc(inputs:^C_Inputs,config:C_Config) {
    root,index:=inputs.catalog.root,inputs.index
    if len(config.roots)==0 { append(&inputs.roots,root) }
    for name in config.roots {
        path:=canonical_path(resolve_path(root,name))
        if !path_is_within(root,path) || validate_plain_path(path)!="" || !os.is_directory(path) {
            c_problem(index,path,"Invalid local C source root"); continue
        }
        append(&inputs.roots,path)
    }
    db:=resolve_path(root,config.database if config.database!="" else "compile_commands.json")
    if config.database=="" && !os.exists(db) { db=join_path(root,"build","compile_commands.json") }
    common:[]string
    if config.database!="" || os.exists(db) {
        c_read_database(inputs,db)
    } else {
        // Explicit include paths, targets and build metadata define their
        // own search environment. Never repair those with host headers.
        flags:=join_path(root,"compile_flags.txt")
        automatic:=len(config.include_dirs)==0 && config.target==""
        use_flags:=automatic && os.exists(flags)
        if automatic && !use_flags { inputs.search=new(C_Header_Search) }
        for dir in inputs.roots { c_discover(inputs,dir) }
        if len(config.roots)==0 { c_skip_ignored_units(inputs) }
        if use_flags && (len(inputs.files)>0 || len(config.headers)>0) {
            options,ok:=c_read_flags(inputs,flags)
            if !ok { return }
            common=options
        }
    }
    // Include directories can expose local headers without making every C
    // file under those directories an entry point.
    for name in config.include_dirs {
        path:=resolve_path(root,name)
        if path_is_within(root,path) { append(&inputs.roots,path) }
    }
    for header in config.headers {
        path:=canonical_path(resolve_path(root,header))
        if !strings.has_suffix(path,".h") || !path_is_within(root,path) || validate_plain_path(path)!="" || !os.is_file(path) {
            c_problem(index,path,"Invalid header entry point"); continue
        }
        append(&inputs.roots,path)
        if c_source_allowed(inputs,path) { inputs.files[path]=nil }
    }
    files:[dynamic]string
    for file in inputs.files { append(&files,file) }
    slice.sort(files[:])
    for file in files {
        args:[dynamic]string; append(&args,"-x","c")
        append(&args,..common)
        append(&args,..inputs.files[file])
        for path in config.include_dirs { append(&args,"-I",resolve_path(root,path)) }
        for value in config.defines { append(&args,cat("-D",value)) }
        if config.standard!="" { append(&args,cat("-std=",config.standard)) }
        if config.target!="" { append(&args,cat("--target=",config.target)) }
        append(&index.units,C_Unit{file=file,arguments=args[:]})
    }
}
