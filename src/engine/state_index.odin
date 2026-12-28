package engine

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:time"
import ast "core:odin/ast"

// A State index borrows one fully attached catalog generation. Build into a
// separate arena, discard it before retiring that catalog, and never patch it
// during a refresh. An empty field denotes the global declaration itself.
State_Target :: struct { owner:^Catalog_Entry, field:string }
State_Access_Kind :: enum u8 { Read, Write, Read_Write, Initialize, Address }
State_Root :: enum { Global, Parameter, Result, Local, Temporary, Context }
State_Site :: struct {
    entry:^Catalog_Entry,
    source:Source_Location,
    target:State_Target,
    kind:State_Access_Kind,
    root:State_Root,
    root_offset:int, // declaration token, disambiguates shadowed locals
    path:string,     // display only, with promoted fields expanded
    assignment:^ast.Assign_Stmt,
    value:^ast.Expr, // nil for unpaired multi-results
    conditional,deferred:bool,
    replaced:^Catalog_Entry, // whole inline record, never a pointer assignment
}
State_Gap :: struct {
    entry:^Catalog_Entry, source:Source_Location, reason:string,
    destination:string, // unresolved assignment spelling, never a target identity
}
// Optional stage timings for the benchmark driver. Keep the per-use timers
// disabled when profiling the cost of a normal State build.
State_Build_Profile :: struct {
    prepare,scan,sort,direct,publish,propagate:time.Duration,
}

State_Options :: struct {
    include_tests,include_dependencies:bool,
    stop:^bool,
    build_profile:^State_Build_Profile,
    parameter_profile:^State_Parameter_Profile,
    alias_limit,alias_depth:int, // zero selects the default bounds
}
State_Index :: struct {
    catalog:^Catalog,
    sites:[]State_Site,
    parameters:[]State_Parameter,
    calls:[]State_Parameter_Call,
    contracts:[]State_Contract,
    contract_counts:[State_Contract_Status]int,
    parameter_path_limit:int,
    by_parameter:map[State_Parameter_Key]int,
    by_target:map[State_Target][]int,
    by_entry:map[^Catalog_Entry][]int,
    replacements:map[^Catalog_Entry][]int,
    parents:map[^Catalog_Entry][dynamic]^Catalog_Entry,
    aliases:map[^Catalog_Entry]^Catalog_Entry,
    promoted:map[State_Target]State_Target,
    records:[]^Catalog_Entry, // sorted declaration spans, including unused fields
    owners:map[^Catalog_Entry]State_Query_Status,
    scope:State_Scope,
    gaps:[]State_Gap,
    by_destination:map[string][dynamic]State_Destination,
    unresolved_destinations,unbound_stores:int,
    ready,incomplete,cancelled:bool,
}

// Direct sites only. Callers can combine these IDs with state_parent_writes
// without classifying an ancestor assignment as a textual field access.
state_accesses :: proc(index:^State_Index,target:State_Target) -> []int {
    return index.by_target[target][:]
}

// Source hands us the identifier token's start, not a display name. An index
// expression, dereference or positional initializer may share that start.
// Reject conflicting targets rather than choosing one by sort order.
state_target_at :: proc(index:^State_Index,file:string,offset:int) -> (State_Target,bool) {
    target,status:=state_token_target(index,{file,offset})
    if status!=.Ready { return {},false }
    return target,true
}

state_token_target :: proc(index:^State_Index,token:State_Token) -> (State_Target,State_Query_Status) {
    file,offset:=token.file,token.offset
    found:State_Target
    lo,hi:=0,len(index.sites)
    for lo<hi {
        mid:=(lo+hi)/2
        s:=index.sites[mid].source
        if s.file<file || s.file==file && s.offset<offset { lo=mid+1 } else { hi=mid }
    }
    for i:=lo;i<len(index.sites);i+=1 {
        s:=&index.sites[i]
        if s.source.file!=file || s.source.offset!=offset { break }
        if s.target.owner==nil { continue }
        if found.owner!=nil && found!=s.target { return {},.Ambiguous }
        found=s.target
    }
    // Global declaration tokens are already initialization sites.
    if found.owner!=nil { return found,index.owners[found.owner] }

    // One pointer per record avoids materializing a map of every field.
    // Top-level record declarations have disjoint source spans.
    lo,hi=0,len(index.records)
    for lo<hi {
        mid:=(lo+hi)/2
        s:=index.records[mid].source
        if s.file<file || s.file==file && s.offset<=offset { lo=mid+1 } else { hi=mid }
    }
    if lo==0 { return {},.Invalid }
    d:=index.records[lo-1]
    if d.source.file!=file || offset>=d.source.end_offset { return {},.Invalid }
    if status:=index.owners[d]; status!=.Ready { return {},status }
    for f in state_structure(d).fields.list { for id in f.names {
        if id.pos.offset==offset { return state_resolve_field(index,d,name_of(id)) }
    } }
    return {},.Invalid
}

// Resolve a type selection to the original declaration. Promoted spellings
// are available for selectors actually seen in this snapshot.
state_field_target :: proc(index:^State_Index,owner:^Catalog_Entry,name:string) -> (State_Target,bool) {
    target,status:=state_resolve_field(index,owner,name)
    if status!=.Ready { return {},false }
    return target,true
}

state_resolve_field :: proc(index:^State_Index,owner:^Catalog_Entry,name:string) -> (State_Target,State_Query_Status) {
    d:=owner
    if alias,ok:=index.aliases[d]; ok { d=alias }
    if d==nil || d.value==nil || name=="" || name=="_" { return {},.Invalid }
    if target,ok:=index.promoted[{d,name}]; ok {
        if target.owner==nil { return {},.Ambiguous }
        return target,.Ready
    }
    record:=state_structure(d)
    if record==nil || record.fields==nil { return {},.Invalid }
    found:=false
    for f in record.fields.list { for id in f.names {
        if name_of(id)!=name { continue }
        if found { return {},.Ambiguous }
        found=true
    } }
    if !found { return {},.Invalid }
    return {d,name},.Ready
}

// Walk the reverse containment graph only for the selected record. This avoids
// materializing the Cartesian product of whole-record assignments and fields.
state_parent_writes :: proc(index:^State_Index,owner:^Catalog_Entry) -> [dynamic]int {
    result:[dynamic]int
    if owner==nil { return result }
    seen:=make(map[^Catalog_Entry]bool); defer delete(seen)
    queue:=make([dynamic]^Catalog_Entry); defer delete(queue)
    append(&queue,owner); seen[owner]=true
    for i:=0; i<len(queue); i+=1 {
        record:=queue[i]
        append(&result,..index.replacements[record][:])
        for parent in index.parents[record] {
            if !seen[parent] { seen[parent]=true; append(&queue,parent) }
        }
    }
    slice.sort(result[:])
    return result
}

State_Builder :: struct {
    c:^Catalog, options:State_Options,
    parameters:[dynamic]^State_Parameter_Draft, // stable across delayed return edges
    arguments:[dynamic]State_Argument,
    deferred_calls:map[^ast.Expr]State_Deferred_Call,
    literal_scopes:map[^ast.Expr]^State_Constant_Scope,
    contracts:[dynamic]State_Contract,
    contract_docs:map[Source_Location][dynamic]^ast.Comment_Group,
    alias_arena:mem.Dynamic_Arena,
    aliases:runtime.Allocator,
    locals:[dynamic]State_Value,
    sites:[dynamic]^State_Site, gaps:[dynamic]State_Gap,
    names:map[Catalog_Name]^Catalog_Entry,
    libraries:map[string]State_Model_Package,
    globals:map[State_Global_Name]^ast.Expr,
    types:map[^Catalog_Entry]State_Type,
    fields:map[State_Target]State_Member,
    records:map[^Catalog_Entry]^State_Record,
    promoted:map[State_Target]State_Member,
    context_record:^Catalog_Entry,
    cancelled:bool,
}
State_Global_Name :: struct { file:^ast.File, offset:int, name:string }

state_stopping :: proc(b:^State_Builder) -> bool {
    if b.options.stop!=nil && sync.atomic_load(b.options.stop) { b.cancelled=true }
    return b.cancelled
}

// Visit only files that need syntax beyond the catalog entries. Retain
// exact directive positions from declaration docs, including inside when.
state_file_declarations :: proc(b:^State_Builder,file:^ast.File,stmt:^ast.Stmt) {
    if stmt==nil || state_stopping(b) { return }
    #partial switch n in stmt.derived {
    case ^ast.Value_Decl:
        state_deferred_declaration(b,n)
        state_declaration_docs(b,file,n)
        if n.is_mutable {
            for x in n.names { b.globals[{file,n.pos.offset,name_of(x)}]=x }
        }
    case ^ast.Block_Stmt: for child in n.stmts { state_file_declarations(b,file,child) }
    case ^ast.When_Stmt: state_file_declarations(b,file,n.body); state_file_declarations(b,file,n.else_stmt)
    case ^ast.Foreign_Block_Decl: state_file_declarations(b,file,n.body)
    }
}

// Grow the site lists in scratch. Publish exactly one packed ID array per
// lookup table so the generation arena never retains superseded capacities.
state_site_lists :: proc(groups:map[$K][dynamic]int) -> map[K][]int {
    count:=0
    for _,ids in groups { count+=len(ids) }
    packed:=make([]int,count)
    result:=make(map[K][]int,len(groups))
    for key,ids in groups {
        n:=len(ids)
        copy(packed[:n],ids[:])
        result[key]=packed[:n]
        packed=packed[n:]
    }
    return result
}

build_state_index :: proc(c:^Catalog,options:=State_Options{}) -> State_Index {
    index:=State_Index{catalog=c,scope={include_tests=options.include_tests,include_dependencies=options.include_dependencies}}
    // File discovery can fall back to the host. Never publish parameter
    // effects, badges or contract decisions for an unintended build.
    problem:=""
    if c==nil || c.syntax_pending || c.syntax_stale || c.cancelled {
        problem="Catalog syntax unavailable"
    } else if !state_valid_target(c.build_target) {
        problem=fmt.aprintf("Unsupported Odin target %q",c.build_target)
    }
    if problem!="" {
        index.incomplete=true
        index.gaps=make([]State_Gap,1)
        index.gaps[0].reason=problem
        return index
    }
    profile:=options.build_profile
    tick:time.Tick
    if profile!=nil { tick=time.tick_now() }
    out:=context.allocator
    scratch:mem.Dynamic_Arena
    mem.dynamic_arena_init(&scratch,runtime.heap_allocator(),runtime.heap_allocator())
    defer mem.dynamic_arena_destroy(&scratch)
    context.allocator=mem.dynamic_arena_allocator(&scratch)
    b:=State_Builder{c=c,options=options}
    backing:=runtime.heap_allocator()
    if p:=options.parameter_profile; p!=nil && p.scratch.procedure!=nil { backing=p.scratch }
    mem.dynamic_arena_init(&b.alias_arena,backing,backing,block_size=16*1024)
    defer mem.dynamic_arena_destroy(&b.alias_arena)
    b.aliases=mem.dynamic_arena_allocator(&b.alias_arena)
    if b.options.alias_limit<=0 { b.options.alias_limit=16 }
    if b.options.alias_depth<=0 { b.options.alias_depth=16 }
    if state_stopping(&b) { return {catalog=c,incomplete=true,cancelled=true} }
    choices:=cleanup_declaration_choices(c)
    if c.unreadable_source!="" { append(&b.gaps,State_Gap{source={file=c.unreadable_source},reason="Unreadable source"}) }
    for d in c.diagnostics {
        if !d.warning { append(&b.gaps,State_Gap{source=d.source,reason=d.message}) }
    }
    // Resolve imported types even when dependency bodies are outside the query.
    // A duplicate in the active scope is never resolved by declaration order.
    scanned:map[^ast.File]bool
    for &entry in c.entries {
        if state_stopping(&b) { break }
        if !entry.active || entry.test_file && !options.include_tests || entry.kind==.Package || entry.kind==.Import || entry.nested_literal { continue }
        if entry.conditional && choices[entry.source]==.No { continue }
        key:=Catalog_Name{entry.package_path,entry.name}
        b.names[key]=nil if key in b.names else &entry
        // A comment before an attribute can be absent from the catalog's
        // single documentation group. Check the source once per file.
        if file:=entry.file; file!=nil {
            done,seen:=scanned[file]
            if done { continue }
            scan:=entry.kind==.Global || !seen && (strings.contains(file.src,STATE_READONLY) || strings.contains(file.src,"deferred_"))
            scanned[file]=scan
            if scan { for stmt in file.decls { state_file_declarations(&b,file,stmt) } }
        }
    }
    b.context_record=b.names[{import_destination(&c.analysis_settings,"","base:runtime"),"Context"}]
    for pkg in State_Model_Package {
        if pkg==.None || pkg==.Builtin { continue }
        path:=import_destination(&c.analysis_settings,"",state_model_package(pkg))
        if path!="" { b.libraries[path]=pkg }
    }
    if profile!=nil { profile.prepare=time.tick_since(tick); tick=time.tick_now() }
    scope:=Projection_Options{include_dependencies=options.include_dependencies,include_tests=options.include_tests}
    for &entry in c.entries {
        if state_stopping(&b) { break }
        if !projection_entry_visible(c,&entry,scope) { continue }
        choice:=choices[entry.source] if entry.conditional else Body_When_Choice.Yes
        if choice==.No { continue }
        for docs in b.contract_docs[entry.source] { state_collect_contracts(&b,&entry,docs,choice==.Unknown) }
        state_scan_entry(&b,&entry,choice==.Unknown)
    }
    if state_stopping(&b) { return {catalog=c,incomplete=true,cancelled=true} }
    state_solve_returns(&b)
    if state_stopping(&b) { return {catalog=c,incomplete=true,cancelled=true} }
    if profile!=nil { profile.scan=time.tick_since(tick); tick=time.tick_now() }
    // Order pointers in scratch, then copy each complete site only once.
    slice.sort_by(b.sites[:],proc(a,b:^State_Site)->bool {
        if a.source.file!=b.source.file { return a.source.file<b.source.file }
        if a.source.offset!=b.source.offset { return a.source.offset<b.source.offset }
        return a.source.end_offset<b.source.end_offset
    })
    if profile!=nil { profile.sort=time.tick_since(tick); tick=time.tick_now() }
    context.allocator=out
    index.scope.target=c.build_target
    index.scope.defines=c.build_defines
    index.scope.excluded=c.excluded[:]
    index.gaps=slice.clone(b.gaps[:])
    for &gap in index.gaps {
        if gap.destination=="" { continue }
        _,destinations,_,_:=map_entry(&index.by_destination,gap.destination)
        append(destinations,State_Destination{&gap,.Possible})
        index.unresolved_destinations+=1
    }
    index.incomplete=len(index.gaps)>0
    index.sites=make([]State_Site,len(b.sites))
    context.allocator=mem.dynamic_arena_allocator(&scratch)
    entries,replacements:map[^Catalog_Entry][dynamic]int
    targets:map[State_Target][dynamic]int
    for s,i in b.sites {
        if i%512==0 && state_stopping(&b) { return {catalog=c,incomplete=true,cancelled=true} }
        index.sites[i]=s^
        index.sites[i].path=strings.clone(s.path,out)
        _,ids,_,_:=map_entry(&entries,s.entry); append(ids,i)
        if s.target.owner!=nil {
            _,sites,_,_:=map_entry(&targets,s.target); append(sites,i)
        } else if s.replaced==nil && (s.kind==.Write || s.kind==.Read_Write) {
            // An indirect store such as p^ = 1 has no declared destination
            // until the origin of p is established.
            index.unbound_stores+=1
        }
        if s.replaced!=nil {
            _,sites,_,_:=map_entry(&replacements,s.replaced); append(sites,i)
        }
    }
    context.allocator=out
    index.by_entry=state_site_lists(entries)
    index.by_target=state_site_lists(targets)
    index.replacements=state_site_lists(replacements)
    // Only retain declaration identities for this generation. Dependency
    // declarations can have accesses in project code even with bodies excluded.
    for &d in c.entries {
        if d.kind!=.Global && d.kind!=.Type { continue }
        if state_stopping(&b) { return {catalog=c,incomplete=true,cancelled=true} }
        if !d.active || d.test_file && !options.include_tests || d.conditional && choices[d.source]==.No {
            index.owners[&d]=.Excluded
        } else if b.names[{d.package_path,d.name}]!=&d {
            index.owners[&d]=.Ambiguous
        } else {
            index.owners[&d]=.Ready
        }
    }
    index.records=make([]^Catalog_Entry,len(b.records))
    pos:=0
    for owner,record in b.records {
        index.records[pos]=owner; pos+=1
        for child in record.inline_records {
            _,parents,_,_:=map_entry(&index.parents,child); append(parents,owner)
        }
    }
    slice.sort_by(index.records,proc(a,b:^Catalog_Entry)->bool {
        if a.source.file!=b.source.file { return a.source.file<b.source.file }
        return a.source.offset<b.source.offset
    })
    for d,typ in b.types {
        if d.kind==.Type && typ.record!=nil && typ.record!=d { index.aliases[d]=typ.record }
    }
    for target,member in b.promoted {
        if member.uncertain { index.promoted[target]={} }
        else if member.target.owner!=nil { index.promoted[target]=member.target }
    }
    if profile!=nil { profile.direct=time.tick_since(tick); tick=time.tick_now() }
    state_publish_parameters(&b,&index,mem.dynamic_arena_allocator(&scratch))
    if profile!=nil { profile.publish=time.tick_since(tick); tick=time.tick_now() }
    if !state_stopping(&b) { state_propagate_calls(&b,&index,mem.dynamic_arena_allocator(&scratch)) }
    if !state_stopping(&b) && len(b.contracts)>0 { state_check_contracts(&b,&index) }
    if state_stopping(&b) { return {catalog=c,incomplete=true,cancelled=true} }
    if profile!=nil { profile.propagate=time.tick_since(tick) }
    index.ready=true
    return index
}
