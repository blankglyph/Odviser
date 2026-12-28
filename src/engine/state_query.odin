package engine

import "core:fmt"

// A selection is tied to one catalog generation. Tokens use the identifier's
// starting byte offset, including the second name of a grouped declaration.
State_Token :: struct { file:string, offset:int }
State_Selection :: union { State_Target, State_Token }
State_Query_Status :: enum { Invalid, Ambiguous, Excluded, Unavailable, Stale, Cancelled, Ready }
State_Scope :: struct {
    include_tests,include_dependencies:bool, // active declarations only
    target:string,
    defines:[]string,
    excluded:[]Excluded_Source,
}

// Both forms are static evidence. Neither proves execution or identifies
// which runtime instance was changed. Keep the original kind and root on site.
State_Evidence :: enum { Direct, Whole_Value }
// Confidence describes the link to a declaration, independent of control
// flow. A matching spelling without a resolved receiver is only a candidate.
State_Confidence :: enum { Unknown, Possible, Resolved }
State_Destination :: struct { gap:^State_Gap, confidence:State_Confidence }
State_Occurrence :: struct {
    id:int,
    site:^State_Site,
    evidence:State_Evidence,
    confidence:State_Confidence,
    op,rhs:string, // borrowed source, empty when there is no unique pairing
}
State_Group :: struct {
    entry:^Catalog_Entry, // nil for package initialization
    indices:[dynamic]int, // into result.occurrences, in source order
    writes,reads:int,     // includes read-modify-write in both
}
State_Query_Result :: struct {
    status:State_Query_Status,
    target:State_Target,
    scope:State_Scope,
    scope_label,empty_message:string,
    occurrences:[]State_Occurrence,
    procedures:[dynamic]State_Group, // ordered by first occurrence
    package_initialization:State_Group,
    writers,readers:int, // unique procedures, excluding package initialization
    project_incomplete:bool,
    project_gaps:[]State_Gap,
    unresolved_destinations,unbound_stores:int, // project-wide
    // These also remain in project_gaps. Never include them in occurrences
    // or procedure totals, even for a selection with no resolved accesses.
    possible_destinations:[]State_Destination,
    calls_untraced:bool,
}

state_selection :: proc(index:^State_Index,selection:State_Selection) -> (State_Target,State_Query_Status) {
    switch key in selection {
    case State_Token: return state_token_target(index,key)
    case State_Target:
        // Check membership before dereferencing a caller's catalog pointer.
        if status:=index.owners[key.owner]; status!=.Ready { return {},status }
        if key.field=="" {
            if key.owner.kind!=.Global { return {},.Invalid }
            return key,.Ready
        }
        if key.owner.kind!=.Type { return {},.Invalid }
        target,status:=state_resolve_field(index,key.owner,key.field)
        if status!=.Ready { return {},status }
        return target,index.owners[target.owner]
    case: return {},.Invalid
    }
}

state_index_status :: proc(index:^State_Index) -> State_Query_Status {
    if index==nil || index.catalog==nil { return .Unavailable }
    c:=index.catalog
    if index.cancelled || c.cancelled { return .Cancelled }
    if c.syntax_stale { return .Stale }
    if !index.ready || c.syntax_pending { return .Unavailable }
    return .Ready
}

state_index_problem :: proc(index:^State_Index) -> string {
    status:=state_index_status(index)
    if status==.Ready { return "" }
    if status==.Unavailable && index!=nil && !index.ready && len(index.gaps)>0 { return index.gaps[0].reason }
    return fmt.aprintf("State unavailable (%v)",status)
}

// Allocate the result in the caller's query arena. Sites, catalog entries and
// diagnostics are borrowed. Release the arena before its State index retires.
// No catalog scans, syntax attachment, or call traversal on the query path.
state_query :: proc(index:^State_Index,selection:State_Selection) -> State_Query_Result {
    if status:=state_index_status(index); status!=.Ready { return {status=status} }
    result:=State_Query_Result{
        scope=index.scope,project_gaps=index.gaps,project_incomplete=index.incomplete,calls_untraced=true,
        unresolved_destinations=index.unresolved_destinations,unbound_stores=index.unbound_stores,
    }
    result.target,result.status=state_selection(index,selection)
    if result.status!=.Ready { return result }
    target:=result.target
    direct:=state_accesses(index,target)
    parents:[dynamic]int
    defer delete(parents)
    name:=target.field
    if name=="" {
        result.scope_label="Global binding"
        name=target.owner.name
    } else {
        result.scope_label="All instances"
        parents=state_parent_writes(index,target.owner)
    }
    result.possible_destinations=index.by_destination[name][:]

    // Both lists are ordered by site ID. A single site reached through more
    // than one route keeps its direct evidence. Distinct tokens always survive.
    rows:=make([]State_Occurrence,len(direct)+len(parents))
    groups:map[^Catalog_Entry]int
    defer delete(groups)
    i,j,count:=0,0,0
    for i<len(direct) || j<len(parents) {
        id:int
        evidence:=State_Evidence.Direct
        if j==len(parents) || i<len(direct) && direct[i]<=parents[j] {
            id=direct[i]; i+=1
        } else {
            id=parents[j]; j+=1
            evidence=.Whole_Value
        }
        if count>0 && rows[count-1].id==id { continue }
        site:=&index.sites[id]
        rows[count]={id=id,site=site,evidence=evidence,confidence=.Resolved,rhs=source_slice(site.entry.file,site.value)}
        if site.assignment!=nil { rows[count].op=site.assignment.op.text }
        group:=&result.package_initialization
        in_proc:=site.entry.kind==.Procedure
        if in_proc {
            pos,found:=groups[site.entry]
            if !found {
                pos=len(result.procedures)
                groups[site.entry]=pos
                append(&result.procedures,State_Group{entry=site.entry})
            }
            group=&result.procedures[pos]
        }
        append(&group.indices,count)
        if site.kind==.Write || site.kind==.Read_Write {
            if in_proc && group.writes==0 { result.writers+=1 }
            group.writes+=1
        }
        if site.kind==.Read || site.kind==.Read_Write {
            if in_proc && group.reads==0 { result.readers+=1 }
            group.reads+=1
        }
        count+=1
    }
    result.occurrences=rows[:count]
    if result.writers==0 { result.empty_message="No direct writes found in this scope" }
    return result
}
