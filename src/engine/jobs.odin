package engine

import "core:os"
import "core:fmt"
import "core:strings"
import "core:mem"
import "core:thread"
import "core:sync"
import "core:time"
import "core:encoding/json"
import "base:runtime"

// Scan compares source on disk with a finished catalog; it never writes.
Job_Kind :: enum { Index, Check, Build, Run, Scan }
Job :: struct {
    owner:Project_Root,
    kind: Job_Kind,
    root: string,
    config: Config,
    arena: mem.Dynamic_Arena,
    worker: ^thread.Thread,
    // Ownership transfers to the replacement worker. Only one generation
    // may use the project syntax store at a time.
    previous_index:^Job,
    git_ignore:^Git_Ignore,
    mutex: sync.Mutex,
    finished, stop_requested: bool,
    index_progress: Index_Progress,
    exit_code: int,
    output, error_output: strings.Builder,
    catalog: Catalog,
    // Optional Explorer inventory. Never part of Catalog or source verification.
    collect_markdown:bool,
    markdown_paths:[dynamic]string,
    diagnostics: [dynamic]Diagnostic,
    mappings: []Source_Map,
    launch_after_build: bool,
    // The file cache is optional. preview_ready publishes the catalog; an editor
    // with a syntax store can subsequently request individual files or a full pass.
    cache_path,cache_error: string,
    preview_ready,ignore_index_cache,read_only_cache,index_c,index_asm,index_ld: bool,
    syntax: Catalog_Syntax,
    syntax_store:^Syntax_Store, full_syntax_requested:bool, syntax_inputs:[dynamic]Pending_Syntax,
    source_guard,scope_guard:Source_Guard,
    // Scan: the sources a catalog was built from, and how many no longer match.
    sources: []Catalog_Source,
    imported_directories: []string,
    changed_sources: int,
}
start_job :: proc(kind:Job_Kind,root:string,config:Config,mappings:[]Source_Map=nil,run_after_build:=false,cache_path:="",sources:[]Catalog_Source=nil,ignore_index_cache:=false,syntax_store:^Syntax_Store=nil,read_only_cache:=false,imported_directories:[]string=nil,owner:=Project_Root{},index_c:=false,index_asm:=false,index_ld:=false,collect_markdown:=false,previous_index:^Job=nil) -> ^Job {
    context.allocator=runtime.default_context().allocator
    j:=new(Job); mem.dynamic_arena_init(&j.arena)
    previous:=context.allocator; context.allocator=mem.dynamic_arena_allocator(&j.arena)
    if previous_index!=nil {
        assert(kind==.Index && previous_index.kind==.Index)
        stop_job(previous_index)
        j.previous_index=previous_index
    }
    j.collect_markdown=collect_markdown
    j.index_c=index_c; j.index_asm=index_asm; j.index_ld=index_ld; j.owner=owner; j.kind=kind; j.root=strings.clone(root); j.launch_after_build=run_after_build
    if kind==.Index { j.index_progress.stage=.Discover }
    j.config=resolved_config(j.root,config)
    if kind==.Index { begin_source_guard(&j.source_guard,j.root,&j.config,&j.scope_guard) }
    map_data,_:=json.marshal(mappings); _=json.unmarshal(map_data,&j.mappings)
    j.cache_path=strings.clone(cache_path); j.ignore_index_cache=ignore_index_cache; j.syntax_store=syntax_store
    j.read_only_cache=read_only_cache
    j.sources=make([]Catalog_Source,len(sources))
    for source,i in sources { j.sources[i]=source; j.sources[i].path=strings.clone(source.path) }
    j.imported_directories=make([]string,len(imported_directories))
    for path,i in imported_directories { j.imported_directories[i]=strings.clone(path) }
    context.allocator=previous
    j.worker=thread.create(job_worker); j.worker.data=j; thread.start(j.worker); return j
}
stop_job :: proc(j:^Job) { if j==nil { return }; sync.mutex_lock(&j.mutex); j.stop_requested=true; sync.mutex_unlock(&j.mutex) }
job_done :: proc(j:^Job) -> bool { if j==nil { return true }; sync.mutex_lock(&j.mutex); done:=j.finished; sync.mutex_unlock(&j.mutex); return done }
// An index job's catalog may be shown once this is true; it may still have syntax_pending.
job_preview_ready :: proc(j:^Job) -> bool { if j==nil { return false }; sync.mutex_lock(&j.mutex); ready:=j.preview_ready || j.finished; sync.mutex_unlock(&j.mutex); return ready }
destroy_job :: proc(j:^Job) {
    if j==nil { return }
    stop_job(j); thread.join(j.worker); thread.destroy(j.worker)
    destroy_source_guard(&j.source_guard); destroy_source_guard(&j.scope_guard)
    mem.dynamic_arena_destroy(&j.arena); free(j,runtime.default_context().allocator)
}
process_creation_mutex:sync.Mutex
executable_path :: proc(root:string) -> string { suffix:=""; when ODIN_OS==.Windows { suffix=".exe" }; return join_path(root,".odviser","build",cat("program",suffix)) }
compiler_command :: proc(j:^Job,kind:Job_Kind) -> [dynamic]string {
    args:[dynamic]string; command:="check"; if kind==.Build { command="build" }
    append(&args,j.config.compiler,command,resolve_path(j.root,j.config.entry_package),"-json-errors")
    if kind==.Build { append(&args,cat("-out:",executable_path(j.root))) }
    if j.config.target!="" { append(&args,cat("-target:",j.config.target)) }
    for collection in j.config.collections { append(&args,cat("-collection:",collection.name,"=",absolute_path(collection.path))) }
    for define in j.config.defines { append(&args,cat("-define:",define)) }; return args
}
is_stopping :: proc(j:^Job) -> bool { sync.mutex_lock(&j.mutex); stop:=j.stop_requested; sync.mutex_unlock(&j.mutex); return stop }
capture_process :: proc(j:^Job,args:[]string) -> int {
    sync.mutex_lock(&process_creation_mutex)
    out_r,out_w,oe:=os.pipe(); if oe!=nil { sync.mutex_unlock(&process_creation_mutex); return -1 }; defer os.close(out_r)
    err_r,err_w,ee:=os.pipe(); if ee!=nil { os.close(out_w); sync.mutex_unlock(&process_creation_mutex); return -1 }; defer os.close(err_r)
    process,start_error:=os.process_start({command=args,working_dir=resolve_path(j.root,j.config.working_directory),stdout=out_w,stderr=err_w})
    os.close(out_w); os.close(err_w)
    sync.mutex_unlock(&process_creation_mutex)
    if start_error!=nil { sync.mutex_lock(&j.mutex); strings.write_string(&j.output,fmt.aprintf("Could not start process: %v\n",start_error)); sync.mutex_unlock(&j.mutex); return -1 }
    buf:[4096]u8; exited:=false; code:=-1; stopped:=false
    for {
        drained:=true
        pipes:=[2]^os.File{out_r,err_r}
        for pipe,i in pipes {
            for _ in 0..<16 {
                has_data,err:=os.pipe_has_data(pipe); if !has_data || err!=nil { break }
                n,read_error:=os.read(pipe,buf[:]); if n==0 || read_error!=nil { break }; drained=false
                sync.mutex_lock(&j.mutex)
                if i==1 && len(strings.to_string(j.error_output))<2*1024*1024 { strings.write_bytes(&j.error_output,buf[:n]) }
                // Bound the visible log to 2 MiB; continue draining pipes beyond that.
                if len(strings.to_string(j.output))<2*1024*1024 { strings.write_bytes(&j.output,buf[:n]) }
                sync.mutex_unlock(&j.mutex)
            }
        }
        if exited && drained { break }
        if !exited {
            if !stopped && is_stopping(j) { _=os.process_kill(process); stopped=true }
            state,wait_error:=os.process_wait(process,timeout=0)
            if wait_error==nil && state.exited { exited=true; code=state.exit_code }
            else if wait_error!=nil && wait_error!=.Timeout { _=os.process_kill(process); state,_=os.process_wait(process); exited=true; code=-1 }
        }
        time.sleep(5*time.Millisecond)
    }; return code
}
Compiler_Position :: struct { file: string, line,column,offset,end_column:int }
Compiler_Error :: struct { type:string, pos:Compiler_Position, msgs:[]string }
Compiler_Errors :: struct { error_count:int, errors:[]Compiler_Error }
decode_diagnostics :: proc(text:string,mappings:[]Source_Map) -> [dynamic]Diagnostic {
    result:[dynamic]Diagnostic; errors:Compiler_Errors
    if json.unmarshal(transmute([]u8)text,&errors)!=nil { return result }
    for e in errors.errors {
        d:=Diagnostic{message=strings.join(e.msgs,"\n"),warning=e.type=="warning",source=Source_Location{file=e.pos.file,line=e.pos.line,column=e.pos.column,offset=e.pos.offset}}
        for m in mappings { if canonical_path(m.file)==canonical_path(e.pos.file) && e.pos.line>=m.line && e.pos.line<=m.last_line { d.graph=m.graph; d.node=m.node; break } }
        append(&result,d)
    }; return result
}
// The UI can read this immutable snapshot before the catalog is published.
job_git_ignore :: proc(j:^Job) -> ^Git_Ignore {
    if j==nil { return nil }
    sync.mutex_lock(&j.mutex); defer sync.mutex_unlock(&j.mutex)
    return j.git_ignore
}

job_worker :: proc(t:^thread.Thread) {
    j:=(^Job)(t.data); context.allocator=mem.dynamic_arena_allocator(&j.arena)
    if j.kind==.Index {
        if j.git_ignore==nil && !is_stopping(j) {
            ignore:=load_git_ignore(j.root,j.config.exclusions,j)
            sync.mutex_lock(&j.mutex); j.git_ignore=ignore; sync.mutex_unlock(&j.mutex)
        }
        destroy_job(j.previous_index); j.previous_index=nil
        if is_stopping(j) { j.catalog.cancelled=true }
        else { build_catalog_into(&j.catalog,j.root,&j.config,j,j.cache_path,&j.syntax,ignore_cache=j.ignore_index_cache) }
        j.exit_code=-1 if j.catalog.cancelled || is_stopping(j) else 0
    }
    else if j.kind==.Scan {
        j.changed_sources=count_changed_sources(j.root,&j.config,j.sources,j,verify_content=true,imported_directories=j.imported_directories)
        j.exit_code=0
    } else if !project_root_current(j.owner) {
        j.exit_code=-1
        strings.write_string(&j.output,ROOT_CHANGED)
    } else {
        _=os.make_directory_all(join_path(j.root,".odviser","build"))
        if j.kind==.Run {
            args:[dynamic]string; append(&args,executable_path(j.root)); append(&args,..j.config.run_arguments[:]); j.exit_code=capture_process(j,args[:])
        } else {
            args:=compiler_command(j,j.kind); j.exit_code=capture_process(j,args[:])
            j.diagnostics=decode_diagnostics(strings.to_string(j.error_output),j.mappings)
            if j.kind==.Build && j.launch_after_build && j.exit_code==0 && !is_stopping(j) {
                sync.mutex_lock(&j.mutex); strings.write_string(&j.output,"\n--- Running ---\n"); sync.mutex_unlock(&j.mutex)
                run_args:[dynamic]string; append(&run_args,executable_path(j.root)); append(&run_args,..j.config.run_arguments[:]); j.exit_code=capture_process(j,run_args[:])
            }
        }
    }
    sync.mutex_lock(&j.mutex); j.finished=true; sync.mutex_unlock(&j.mutex)
}
