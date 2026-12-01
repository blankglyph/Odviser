package engine

// Some Odin allocators retire a single allocation unconditionally, some
// reject .Free, and scratch/stack frees can depend on allocation order.
Cleanup_Free_Mode :: enum { Bulk_Only, Individual, Order_Dependent, Unspecified }
cleanup_free_mode :: proc(factory:string) -> Cleanup_Free_Mode {
    switch factory {
    case "core:mem.buddy_allocator","core:mem.rollback_stack_allocator","core:mem.small_stack_allocator": return .Individual
    case "core:mem.stack_allocator","core:mem.scratch_allocator": return .Order_Dependent
    }
    return .Bulk_Only
}

Memory_Release_Effect :: enum { Effective, Possible, Rejected, Mismatch }
Memory_Release_Group :: struct {
    excluded:map[int]bool, // allocation instances excluded by the callable supplied at their caller
    allocator:Memory_Allocator,
    seeds:[dynamic]int,
    strict,uses:map[int]bool,
    mode:Cleanup_Free_Mode,
    index:int,
    origins,other_origins:Cleanup_Origins, // matched allocator inputs, keyed by allocator value
    released,possible:Cleanup_Origins,
    effects:map[int]Memory_Release_Effect, // capability and supplied allocator for this group
}
Memory_Release_Match :: struct {
    origins,accepted,used:bit_set[Cleanup_Free_Mode],
    owner,actual:int,
    unmatched,strict,extra_allocator:bool,
}

// Containers release using their recorded allocator. For raw storage the
// supplied allocator must match its origin before its .Free can succeed.
memory_release_effects :: proc(idx:^Cleanup_Index,groups:[]Memory_Release_Group,o:^Memory_Overview) -> []Memory_Release_Effect {
    matches:=make([]Memory_Release_Match,len(idx.releases))
    for &m in matches { m.owner= -1; m.actual= -1 }
    for g in groups {
        targets:=make(map[int]bool)
        for ri in g.allocator.releases { targets[ri]=true }
        for ri in g.uses {
            m:=&matches[ri]; m.used+={g.mode}
            if !targets[ri] { m.extra_allocator=true }
            if m.actual== -1 { m.actual=g.index } else if m.actual!=g.index { m.actual= -2 }
        }
        for ri in g.allocator.releases {
            m:=&matches[ri]; m.origins+={g.mode}
            m.strict=m.strict || g.strict[ri]
            if m.owner== -1 { m.owner=g.index } else if m.owner!=g.index { m.owner= -2 }
            if !g.strict[ri] || g.uses[ri] { m.accepted+={g.mode} }
            else { m.unmatched=true }
        }
    }
    effects:=make([]Memory_Release_Effect,len(matches))
    for m,i in matches {
        if idx.releases[i].guard==GUARD_FALSE { effects[i]=.Rejected; continue }
        modes:=m.accepted
        if modes=={} {
            if m.origins!={} && m.used!={} { effects[i]=.Mismatch }
            modes=m.origins if m.origins!={} else m.used
        }
        // An unbound allocator parameter can have the same backing as
        // another input, and its individual-free capability is unknown.
        if .Unspecified in m.origins || .Unspecified in m.used { effects[i]=.Possible }
        else if effects[i]!=.Mismatch {
            if modes=={} || m.origins!={} && m.accepted=={} && m.used=={} { effects[i]=.Possible }
            else if modes=={.Bulk_Only} { effects[i]=.Rejected }
            else if .Order_Dependent in modes || .Bulk_Only in modes || m.unmatched && m.used!={} || m.strict && m.extra_allocator { effects[i]=.Possible }
        }
        release:=idx.releases[i]
        route,effect:=allocator_release_route(idx,o,release,m.owner,m.actual,effects[i])
        effects[i]=effect; o.release_routes[i]=route
        if release.through!=0 { continue }
        kind:Memory_Warning_Kind
        if route!=.Normal && route!=.Resize_Result {
            kind=.Allocator_Mismatch
        } else { switch effects[i] {
        case .Effective: continue
        case .Mismatch:
            if idx.shared[release.value] || idx.fallback[release.value] { continue }
            kind=.Allocator_Mismatch
        case .Rejected: kind=.Arena_Release
        case .Possible: kind=.Possible_Release
        }
        }
        allocator:=m.owner
        if allocator<0 && effects[i]==.Rejected { allocator=m.actual }
        append(&o.warnings,Memory_Warning{kind=kind,site=release.site,owner= -1,allocator=max(-1,allocator),allocation= -1,reset_subject={.Release,i}})
    }
    return effects
}
