package engine

import "base:runtime"
import "core:mem"
import "core:slice"
import "core:strings"
import "core:sync"
import ast "core:odin/ast"

// A State index borrows one fully attached catalog generation. Build into a
// separate arena, discard it before retiring that catalog, and never patch it
// during a refresh. An empty field denotes the global declaration itself.
State_Target :: struct { owner:^Catalog_Entry, field:string }
State_Access_Kind :: enum { Read, Write, Read_Write, Initialize, Address }
State_Root :: enum { Global, Parameter, Result, Local, Temporary, Context }
State_Site :: struct {
    entry:^Catalog_Entry,
    source:Source_Location,
    target:State_Target,
    kind:State_Access_Kind,
    root:State_Root,
    root_offset:int, // declaration token, disambiguates shadowed locals
    path:string,     // display only, with promoted fields expanded
    conditional,deferred:bool,
    replaced:^Catalog_Entry, // whole inline record, never a pointer assignment
}
State_Gap :: struct { entry:^Catalog_Entry, source:Source_Location, reason:string }
State_Options :: struct { include_tests,include_dependencies:bool, stop:^bool }
State_Index :: struct {
    catalog:^Catalog,
    sites:[]State_Site,
    by_target:map[State_Target][dynamic]int,
    by_entry:map[^Catalog_Entry][dynamic]int,
    replacements:map[^Catalog_Entry][dynamic]int,
    parents:map[^Catalog_Entry][dynamic]^Catalog_Entry,
    aliases:map[^Catalog_Entry]^Catalog_Entry,
    promoted:map[State_Target]State_Target,
    gaps:[]State_Gap,
    incomplete,cancelled:bool,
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
    lo,hi:=0,len(index.sites)
    for lo<hi {
        mid:=(lo+hi)/2
        s:=index.sites[mid].source
        if s.file<file || s.file==file && s.offset<offset { lo=mid+1 } else { hi=mid }
    }
    found:State_Target
    for i:=lo;i<len(index.sites);i+=1 {
        s:=&index.sites[i]
        if s.source.file!=file || s.source.offset!=offset { break }
        if s.target.owner==nil { continue }
        if found.owner!=nil && found!=s.target { return {},false }
        found=s.target
    }
    return found,found.owner!=nil
}

// Resolve a type selection to the original declaration. Promoted spellings
// are available for selectors actually seen in this snapshot.
state_field_target :: proc(index:^State_Index,owner:^Catalog_Entry,name:string) -> (State_Target,bool) {
    d:=owner
    if alias,ok:=index.aliases[d]; ok { d=alias }
    if d==nil || d.value==nil || name=="" || name=="_" { return {},false }
    if target,ok:=index.promoted[{d,name}]; ok { return target,true }
    record:=state_structure(d)
    if record==nil || record.fields==nil { return {},false }
    found:=false
    for f in record.fields.list { for id in f.names {
        if name_of(id)!=name { continue }
        if found { return {},false }
        found=true
    } }
    return {d,name},found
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
    sites:[dynamic]State_Site, gaps:[dynamic]State_Gap,
    names:map[Catalog_Name]^Catalog_Entry,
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

state_global_names :: proc(b:^State_Builder,file:^ast.File,stmt:^ast.Stmt) {
    if stmt==nil { return }
    #partial switch n in stmt.derived {
    case ^ast.Value_Decl:
        if n.is_mutable {
            for x in n.names { b.globals[{file,n.pos.offset,name_of(x)}]=x }
        }
    case ^ast.Block_Stmt: for child in n.stmts { state_global_names(b,file,child) }
    case ^ast.When_Stmt: state_global_names(b,file,n.body); state_global_names(b,file,n.else_stmt)
    case ^ast.Foreign_Block_Decl: state_global_names(b,file,n.body)
    }
}

build_state_index :: proc(c:^Catalog,options:=State_Options{}) -> State_Index {
    index:=State_Index{catalog=c}
    if c==nil || c.syntax_pending || c.syntax_stale || c.cancelled {
        index.incomplete=true
        index.gaps=make([]State_Gap,1)
        index.gaps[0].reason="Catalog syntax unavailable"
        return index
    }
    out:=context.allocator
    scratch:mem.Dynamic_Arena
    mem.dynamic_arena_init(&scratch,runtime.heap_allocator(),runtime.heap_allocator())
    defer mem.dynamic_arena_destroy(&scratch)
    context.allocator=mem.dynamic_arena_allocator(&scratch)
    b:=State_Builder{c=c,options=options}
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
        if entry.kind==.Global && entry.file!=nil && !scanned[entry.file] {
            scanned[entry.file]=true
            for stmt in entry.file.decls { state_global_names(&b,entry.file,stmt) }
        }
    }
    b.context_record=b.names[{import_destination(&c.analysis_settings,"","base:runtime"),"Context"}]
    scope:=Projection_Options{include_dependencies=options.include_dependencies,include_tests=options.include_tests}
    for &entry in c.entries {
        if state_stopping(&b) { break }
        if !projection_entry_visible(c,&entry,scope) { continue }
        choice:=choices[entry.source] if entry.conditional else Body_When_Choice.Yes
        if choice!=.No { state_scan_entry(&b,&entry,choice==.Unknown) }
    }
    if state_stopping(&b) { return {catalog=c,incomplete=true,cancelled=true} }
    slice.sort_by(b.sites[:],proc(a,b:State_Site)->bool {
        if a.source.file!=b.source.file { return a.source.file<b.source.file }
        if a.source.offset!=b.source.offset { return a.source.offset<b.source.offset }
        return a.source.end_offset<b.source.end_offset
    })
    context.allocator=out
    index.gaps=slice.clone(b.gaps[:])
    index.incomplete=len(index.gaps)>0
    index.sites=slice.clone(b.sites[:])
    for &s,i in index.sites {
        if i%512==0 && state_stopping(&b) { return {catalog=c,incomplete=true,cancelled=true} }
        s.path=strings.clone(s.path)
        _,ids,_,_:=map_entry(&index.by_entry,s.entry); append(ids,i)
        if s.target.owner!=nil {
            _,sites,_,_:=map_entry(&index.by_target,s.target); append(sites,i)
        }
        if s.replaced!=nil {
            _,sites,_,_:=map_entry(&index.replacements,s.replaced); append(sites,i)
        }
    }
    for owner,record in b.records {
        for child in record.inline_records {
            _,parents,_,_:=map_entry(&index.parents,child); append(parents,owner)
        }
    }
    for d,typ in b.types {
        if d.kind==.Type && typ.record!=nil && typ.record!=d { index.aliases[d]=typ.record }
    }
    for target,member in b.promoted {
        if member.target.owner!=nil && !member.uncertain { index.promoted[target]=member.target }
    }
    return index
}
