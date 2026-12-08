package main

import e "../engine"

// Coverage and fate are independent. A visible release can be valid on
// its path even when a search could not check all callers or later uses.
memory_partial_outcome :: proc(v:^Cleanup_Review_View,ai:int,oi: int = -1)->bool {
    o:=&v.overview
    if v.scope.projection.incomplete || o.limited || o.interrupted || e.memory_index_incomplete(&v.index) { return true }
    if ai<0 || ai>=len(o.allocations) { return false }
    a:=&o.allocations[ai]
    if a.order_limited { return true }
    if ai<len(v.index.allocations) {
        site:=v.index.allocations[ai].site
        if v.index.summarized_containers[site.entry] { return true }
        if site.path>=0 && site.path<len(v.index.paths) {
            iteration:=v.index.paths[site.path].iteration
            if iteration>=0 && iteration<len(v.index.iterations) && v.index.iterations[iteration].summary { return true }
        }
    }
    if oi<0 || oi>=len(a.outcomes) { return false }
    x:=a.outcomes[oi]
    return x.limited || x.lifetime.stop==.Search_Limit
}

memory_assessment :: proc(v:^Cleanup_Review_View,p:e.Memory_Evidence)->string {
    if v.overview.interrupted || e.cleanup_stopping(&v.index) { return "Analysis interrupted" }
    q:=p.selection
    oi:=q.outcome if e.memory_outcome_selection(q) else -1
    if p.stop==.Search_Limit || memory_partial_outcome(v,p.allocation,oi) { return "Incomplete analysis" }
    #partial switch p.stop {
    case .Unknown_Continuation,.Unknown_Origin,.Shared_Storage,.Opaque_Call,.External_Result,.Invalid_Selection:
        return "Unknown or unsupported"
    }
    if q.kind==.Warning && q.index>=0 && q.index<len(v.overview.warnings) {
        w:=v.overview.warnings[q.index]
        return memory_level_label(memory_finding_level(&v.overview,w))
    }
    if !e.memory_outcome_selection(q) { return "Conditional evidence" if p.possible || p.stop==.Async_Order else "Observed evidence" }
    switch p.fate {
    case .Unresolved,.Handed_Off: return "Unknown or unsupported"
    case .Possibly_Released,.Unreleased: return "Possible hazard"
    case .Mixed: return "Path-dependent"
    case .Released:
        if p.possible || p.release_reasons!={} || p.stop!=.Complete { return "Conditional release" }
        return "Release established on this path"
    case .Stored: return "Storage observed"
    case .Transferred: return "Transfer observed"
    case .Temp,.Arena:
        if p.lifetime.state==.Conditional { return "Conditional reset" }
        if p.lifetime.state==.Traced { return "Reset established on this path" }
        return "Reset unverified"
    }
    return "Unknown or unsupported"
}
