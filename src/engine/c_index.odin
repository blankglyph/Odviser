package engine

import "base:runtime"
import "core:dynlib"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync/chan"
import "core:thread"

// All results belong to the caller's arena. They may borrow Odin strings,
// but contain no pointers into Clang or into a mutable Odin syntax tree.
C_Index :: struct {
    navigation:C_Navigation `json:"-"`,
    compiler,resource_dir:string,
    incomplete:bool,
    units:[dynamic]C_Unit,
    functions:[dynamic]C_Function,
    references:[dynamic]C_Reference,
    bindings:[dynamic]C_Binding,
    exports:[dynamic]C_Export,
    calls:[dynamic]C_Call,
    diagnostics:[dynamic]Diagnostic,
}
C_Unit :: struct {
    file,target:string,
    arguments:[]string,
    includes:[dynamic]string,
    pointer_bits:int,
    parsed,matches_target:bool,
}
C_Function :: struct {
    key,symbol,name,signature:string,
    source,identifier:Source_Location,
    unit:int,
    definition,internal,prototype,c_abi,variadic:bool,
    params:[]string,
    result:string,
}
C_Reference :: struct { from_key,symbol,name:string, source:Source_Location }
C_Status :: enum { Unknown, Resolved, Declaration_Only, Ambiguous, Incompatible, Indirect }
C_Target :: struct {
    status:C_Status,
    key,reason:string,
    source:Source_Location,
    candidates:[dynamic]Source_Location,
}
C_Export :: struct {
    key,symbol:string,
    source:Source_Location,
    c_abi,conditional:bool,
}
C_Binding :: struct {
    key,library,symbol:string,
    paths:[]string,
    source:Source_Location,
    declarations:[dynamic]Source_Location,
    target:C_Target,
}
C_Call :: struct {
    from_key,binding_key,symbol,name:string,
    source:Source_Location,
    target:C_Target,
}

C_Scan :: struct {
    ctx:runtime.Context,
    inputs:^C_Inputs,
    api:^Clang_API,
    unit:int,
    tu:rawptr,
    caller:string,
    files:map[rawptr]string,
    sites:map[Source_Location]int,
}

c_local_file :: proc(s:^C_Scan,file:rawptr) -> string {
    if file==nil { return "" }
    if path,ok:=s.files[file]; ok { return path }
    path:=canonical_path(clang_text(s.api,s.api.getFileName(file)))
    if !c_source_allowed(s.inputs,path) { path="" }
    s.files[file]=path
    return path
}

c_location :: proc(s:^C_Scan,pos:CX_Location) -> Source_Location {
    file:rawptr
    line,column,offset:u32
    s.api.getExpansionLocation(pos,&file,&line,&column,&offset)
    return {c_local_file(s,file),int(line),int(column),int(offset),int(offset)}
}

c_span :: proc(s:^C_Scan,cur:CX_Cursor) -> Source_Location {
    extent:=s.api.getCursorExtent(cur)
    loc:=c_location(s,s.api.getRangeStart(extent))
    end:=c_location(s,s.api.getRangeEnd(extent))
    if loc.file==end.file { loc.end_offset=max(loc.offset,end.offset) }
    return loc
}

c_inclusion :: proc "c" (file:rawptr,stack:^CX_Location,depth:u32,data:rawptr) {
    s:=(^C_Scan)(data)
    context=s.ctx
    path:=c_local_file(s,file)
    if path!="" && s.inputs.job!=nil { c_capture_source(s,file,path) }
    if depth==0 { return }
    if path!="" { append(&s.inputs.index.units[s.unit].includes,path) }
}

c_symbol :: proc(s:^C_Scan,cur:CX_Cursor) -> string {
    usr:=clang_text(s.api,s.api.getCursorUSR(cur))
    if usr=="" { return "" }
    // The USR for static functions can include only the basename. Static
    // inline definitions in a shared header are also distinct in each unit.
    if s.api.getCursorLinkage(cur)==2 { return cat("c:local:",s.inputs.index.units[s.unit].file,"::",usr) }
    // Never bridge two different build targets through the same C USR.
    return cat("c:external:",s.inputs.index.units[s.unit].target,"::",usr)
}

// CXTypeKind values from clang-c/Index.h. Use Clang's target widths even
// when scanning a different architecture from the one running the editor.
c_abi_type :: proc(api:^Clang_API,t:CX_Type) -> string {
    canonical:=api.getCanonicalType(t)
    prefix:string
    switch canonical.kind {
    case 2: return "void"
    case 3: return "bool"
    case 4..=12: prefix="u"
    case 13..=20: prefix="i"
    case 21,22: prefix="f"
    case 101: return "ptr"
    case: return "?"
    }
    size:=api.Type_getSizeOf(canonical)
    if size<=0 { return "?" }
    return fmt.aprintf("%s%d",prefix,8*size)
}

c_function :: proc(s:^C_Scan,cur:CX_Cursor) -> string {
    index,api:=s.inputs.index,s.api
    id:=c_location(s,api.getCursorLocation(cur))
    if id.file=="" { return "" }
    linkage:=api.getCursorLinkage(cur)
    if linkage!=2 && linkage!=4 { return "" }
    name:=clang_text(api,api.getCursorSpelling(cur))
    symbol:=c_symbol(s,cur)
    if symbol=="" || name=="" { return "" }
    id.end_offset+=len(name)
    internal:=linkage==2
    typ:=api.getCursorType(cur)
    signature:=clang_text(api,api.getTypeSpelling(typ))
    definition:=api.isCursorDefinition(cur)!=0
    f:=C_Function{unit=s.unit,name=name,signature=signature,symbol=symbol,internal=internal,
        source=c_span(s,cur),identifier=id,definition=definition,prototype=typ.kind==111,
        c_abi=api.getFunctionTypeCallingConv(typ)==1,variadic=api.isFunctionTypeVariadic(typ)!=0,
        result=c_abi_type(api,api.getResultType(typ))}
    f.key=fmt.aprintf("%s@%s:%d",symbol,id.file,id.offset)
    if definition && !internal && id.file!=index.units[s.unit].file {
        f.key=cat(f.key,"::",index.units[s.unit].file)
    }
    count:=api.getNumArgTypes(typ)
    if count>0 {
        f.params=make([]string,count)
        for &param,i in f.params { param=c_abi_type(api,api.getArgType(typ,u32(i))) }
    }
    // A typedef in a shared prototype can have different representations
    // under different defines, even when its displayed spelling is identical.
    if !internal && !definition {
        if prior,ok:=s.sites[id]; ok {
            previous:=&index.functions[prior]
            if previous.signature==signature && previous.symbol==symbol && previous.result==f.result &&
               previous.c_abi==f.c_abi && slice.equal(previous.params,f.params) { return "" }
            f.key=cat(f.key,"::",index.units[s.unit].file)
        }
        s.sites[id]=len(index.functions)
    }
    append(&index.functions,f)
    return f.key if definition else ""
}

c_visit :: proc "c" (cur,parent:CX_Cursor,data:rawptr) -> u32 {
    s:=(^C_Scan)(data)
    context=s.ctx
    api,index:=s.api,s.inputs.index
    CONTINUE :: 1
    RECURSE :: 2
    FUNCTION :: 8
    DECL_REF :: 101
    CALL :: 103
    switch cur.kind {
    case FUNCTION:
        caller:=c_function(s,cur)
        if caller!="" {
            old:=s.caller; s.caller=caller
            api.visitChildren(cur,c_visit,data)
            s.caller=old
        }
        return CONTINUE
    case CALL,DECL_REF:
        target:=api.getCursorReferenced(cur)
        source:=c_span(s,cur)
        if source.file=="" { return CONTINUE }
        if cur.kind==DECL_REF && target.kind!=FUNCTION { return CONTINUE }
        name:=clang_text(api,api.getCursorSpelling(cur))
        symbol:string
        if target.kind==FUNCTION { symbol=c_symbol(s,target) }
        if cur.kind==DECL_REF {
            if symbol!="" { append(&index.references,C_Reference{s.caller,symbol,name,source}) }
        } else if s.caller!="" {
            call:=C_Call{from_key=s.caller,name=name,source=source,symbol=symbol}
            if target.kind!=FUNCTION { call.target={status=.Indirect,reason="No direct function target"} }
            append(&index.calls,call)
        }
    }
    return RECURSE
}

// Each slot has its own Clang index. Only parseTranslationUnit runs on
// workers. The indexing thread owns header discovery and all catalog writes.
C_Parse :: struct {
    handle,tu:rawptr,
    unit,attempt:int,
    ready:bool,
    diagnostics:[dynamic]Diagnostic,
    failed:bool,
}

C_Parse_Pool :: struct {
    api:^Clang_API,
    job:^Job,
    units:[]C_Unit,
    resource_dir:string,
    pending,done:chan.Chan(^C_Parse),
}

c_parse_worker :: proc(t:^thread.Thread) {
    pool:=(^C_Parse_Pool)(t.data)
    for {
        task,ok:=chan.recv(pool.pending)
        if !ok { return }
        if pool.job==nil || !is_stopping(pool.job) { c_parse_attempt(pool,task) }
        chan.send(pool.done,task)
    }
}

c_parse_attempt :: proc(pool:^C_Parse_Pool,task:^C_Parse) {
    runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
    unit:=&pool.units[task.unit]
    context.allocator=context.temp_allocator
    resource:=pool.resource_dir
    argv:=make([]cstring,len(unit.arguments)+int(resource!=""))
    if resource!="" { argv[len(unit.arguments)]=strings.clone_to_cstring(cat("-resource-dir=",resource)) }
    for arg,j in unit.arguments { argv[j]=strings.clone_to_cstring(arg) }
    task.tu=pool.api.parseTranslationUnit(task.handle,strings.clone_to_cstring(unit.file),raw_data(argv),i32(len(argv)),nil,0,0)
}

c_parse_diagnostics :: proc(s:^C_Scan,task:^C_Parse,can_retry:bool) -> (retry:bool) {
    api,tu:=s.api,task.tu
    if tu==nil { return }
    unit:=&s.inputs.index.units[task.unit]
    s.files=nil
    for i in 0..<api.getNumDiagnostics(tu) {
        d:=api.getDiagnostic(tu,i)
        defer api.disposeDiagnostic(d)
        loc:=c_location(s,api.getDiagnosticLocation(d))
        if loc.file=="" { loc={file=unit.file} }
        warning:=api.getDiagnosticSeverity(d)<3
        append(&task.diagnostics,Diagnostic{message=clang_text(api,api.getDiagnosticSpelling(d)),source=loc,warning=warning})
        if !warning { task.failed=true }
    }
    if task.failed && can_retry && c_retry_header(s.inputs,unit,task.diagnostics[:]) {
        api.disposeTranslationUnit(tu)
        task.tu=nil
        task.failed=false
        clear(&task.diagnostics)
        return true
    }
    return
}

c_extract_unit :: proc(s:^C_Scan,task:^C_Parse) {
    api,index,tu:=s.api,s.inputs.index,task.tu
    unit:=&index.units[task.unit]
    if tu==nil { c_problem(index,unit.file,"libclang could not parse this translation unit"); return }
    s.unit=task.unit
    s.files=nil
    append(&index.diagnostics,..task.diagnostics[:])
    // Only the final attempt contributes includes, captured source and AST
    // records. Earlier attempts can have different preprocessing results.
    if info:=api.getTranslationUnitTargetInfo(tu); info!=nil {
        unit.target=clang_text(api,api.TargetInfo_getTriple(info))
        unit.pointer_bits=int(api.TargetInfo_getPointerWidth(info))
        api.TargetInfo_dispose(info)
    }
    s.tu=tu
    api.getInclusions(tu,c_inclusion,s)
    // A recovery AST may contain synthesized functions with invented types.
    if task.failed { index.incomplete=true; return }
    unit.parsed=true
    unit.matches_target=c_matching_target(s.inputs.catalog.build_target,unit.target)
    api.visitChildren(api.getTranslationUnitCursor(tu),c_visit,s)
    return
}

c_start_parsers :: proc(pool:^C_Parse_Pool,width:int) -> []^thread.Thread {
    if width<=1 { return nil }
    err:runtime.Allocator_Error
    pool.pending,err=chan.create(chan.Chan(^C_Parse),width,context.allocator)
    if err!=nil { return nil }
    pool.done,err=chan.create(chan.Chan(^C_Parse),width,context.allocator)
    if err!=nil { return nil }
    workers:=make([]^thread.Thread,width)
    for &worker,i in workers {
        worker=thread.create(c_parse_worker)
        if worker==nil { return workers[:i] }
        worker.data=pool
        thread.start(worker)
    }
    return workers
}

// A worker owns a slot between send and receive. With one request per slot
// the completion queue has room for every worker even if we stop reading.
c_run_parsers :: proc(s:^C_Scan,slots:[]C_Parse) -> bool {
    MAX_RETRIES :: 8
    job,api,index:=s.inputs.job,s.api,s.inputs.index
    pool:=C_Parse_Pool{api=api,job=job,units=index.units[:],resource_dir=index.resource_dir}
    workers:=c_start_parsers(&pool,len(slots))
    defer {
        if len(workers)>0 { chan.close(pool.pending) }
        for worker in workers { thread.join(worker); thread.destroy(worker) }
        chan.destroy(pool.pending)
        chan.destroy(pool.done)
    }
    // Use the indexing thread for a single file or if workers are unavailable.
    width:=1 if len(workers)==0 else len(slots)
    if width>1 { for &slot in slots { chan.send(pool.pending,&slot) } }
    for next:=0; next<len(pool.units); {
        if job!=nil && is_stopping(job) { return false }
        task:=&slots[0]
        if width==1 { c_parse_attempt(&pool,task) }
        else { task,_=chan.recv(pool.done) }
        if job!=nil && is_stopping(job) { return false }
        if c_parse_diagnostics(s,task,task.attempt<MAX_RETRIES) {
            task.attempt+=1
            if width>1 { chan.send(pool.pending,task) }
            continue
        }
        task.ready=true
        // Commit in file order, even when later parses finish first.
        // This keeps shared prototypes, captured headers and diagnostics
        // identical to a serial scan. Refill each freed slot immediately.
        for next<len(pool.units) {
            front:=&slots[next%width]
            if !front.ready { break }
            if job!=nil && is_stopping(job) { return false }
            c_extract_unit(s,front)
            if front.tu!=nil { api.disposeTranslationUnit(front.tu) }
            index_advance(job)
            front^={handle=front.handle,unit=next+width}
            if width>1 && front.unit<len(pool.units) { chan.send(pool.pending,front) }
            next+=1
        }
    }
    return true
}

c_parse_units :: proc(s:^C_Scan) -> bool {
    // Limit resident Clang trees independently of the project size. Allow
    // 256 MiB per tree for admission when the host reports available memory.
    MAX_LIVE :: 6
    api,index:=s.api,s.inputs.index
    limit:=min(MAX_LIVE,max(1,os.get_processor_core_count()),len(index.units))
    when ODIN_OS==.Linux || ODIN_OS==.Windows {
        if limit>1 { limit=memory_worker_plan(limit,len(index.units),1,memory_available_mib(),256) }
    }
    slots:[MAX_LIVE]C_Parse
    width:=0
    for i in 0..<limit {
        handle:=api.createIndex(0,0)
        if handle==nil { break }
        slots[i]={handle=handle,unit=i}
        width+=1
    }
    if width==0 { c_problem(index,s.inputs.catalog.root,"Cannot create Clang index"); return false }
    // c_run_parsers joins all workers before returning, including on
    // cancellation. A slot may still hold a tree that was never extracted.
    defer for slot in slots[:width] {
        if slot.tu!=nil { api.disposeTranslationUnit(slot.tu) }
        api.disposeIndex(slot.handle)
    }
    return c_run_parsers(s,slots[:width])
}

build_c_index :: proc(c:^Catalog,config:=C_Config{},job:^Job=nil) -> (index:C_Index) {
    if c.cancelled || c.syntax_stale || c.unreadable_source!="" {
        c_problem(&index,c.root,"Cannot resolve C calls against an incomplete Odin catalog")
        return
    }
    inputs:=C_Inputs{catalog=c,index=&index,job=job}
    c_collect_inputs(&inputs,config)
    if job!=nil && len(index.units)==0 { return }
    if len(index.units)>0 {
        index_stage(job,.C_Files,len(index.units))
        api:Clang_API
        if !open_clang(&api) {
            c_problem(&index,c.root,"Cannot load libclang. Set ODVISER_LIBCLANG to its absolute path.")
            return
        }
        defer dynlib.unload_library(api.__handle)
        index.compiler=clang_text(&api,api.getClangVersion())
        index.resource_dir=clang_resource_dir(index.compiler)
        scan:=C_Scan{ctx=context,inputs=&inputs,api=&api}
        if !c_parse_units(&scan) { return }
    }
    resolve_c_calls(c,&index,config)
    return
}
