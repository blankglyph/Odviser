package engine

import "core:slice"

// All ranges start AFTER current-generation parameter initialization.
// Nothing in a stored record may point at the old builder or its scratch.
Memory_Leaf_Mark :: struct {
    allocations,releases,bindings,reads,derefs,refs,contexts:int,
    fields,stores,calls,decisions,paths,borrows,scopes,allocated,snapshots:int,
}

memory_leaf_mark :: proc(idx:^Cleanup_Index,b:^Cleanup_Builder)->Memory_Leaf_Mark {
    return {len(idx.allocations),len(idx.releases),len(idx.local_bindings),len(idx.reads),
            len(idx.dereferences),len(idx.reference_accesses),len(idx.context_events),
            len(idx.fields),len(idx.stores),len(idx.call_sites),len(idx.conditions.nodes),
            len(idx.paths),len(idx.borrow_uses),len(b.local_scopes),len(b.allocated_values),len(idx.invalidation_snapshots)}
}

leaf_local_value :: proc(c:^Memory_Leaf_Capture,v:int)->int {
    if v==0 { return 0 }
    if v<=c.start { for id,i in c.params { if v==id { return LEAF_PARAM-i } } }
    if v==c.result { return LEAF_RESULT }
    if v==c.ambient { return LEAF_AMBIENT }
    if v==c.temp { return LEAF_TEMP }
    if v<=c.start || v-c.start>LEAF_PARAM-len(c.params) { c.failed=true; return 0 }
    return v-c.start
}

leaf_local_proof :: proc(c:^Memory_Leaf_Capture,id:int)->int {
    if id==0 { return 0 }
    if id<=c.proof { c.failed=true; return 0 }
    return id-c.proof
}

leaf_local_site :: proc(c:^Memory_Leaf_Capture,s:Cleanup_Site)->Cleanup_Site {
    s:=s
    if s.entry!=c.entry || s.guard!=GUARD_TRUE || s.path!=0 || s.source.file!=c.source.file { c.failed=true }
    s.entry=0
    s.source.file=""
    s.source.line-=c.source.line
    if s.source.line==0 { s.source.column-=c.source.column }
    s.source.offset-=c.source.offset
    s.source.end_offset-=c.source.offset
    s.binding=leaf_local_proof(c,s.binding)
    s.defer_run.registration=leaf_local_value(c,s.defer_run.registration)
    s.defer_run.execution=leaf_local_value(c,s.defer_run.execution)
    return s
}

leaf_local_access :: proc(c:^Memory_Leaf_Capture,site:Cleanup_Site,value,slot:int)->Memory_Leaf_Access {
    s:=leaf_local_site(c,site)
    if s.deferred || s.defer_run!={} || s.text!=s.label { c.failed=true }
    p:=s.source
    fields:=[8]int{p.offset,p.end_offset-p.offset,p.line,p.column,s.order,s.binding,leaf_local_value(c,value),leaf_local_value(c,slot)}
    result:Memory_Leaf_Access
    for v,i in fields {
        if v<0 || v>int(max(u16)) { c.failed=true; return {} }
        result[i]=u16(v)
    }
    return result
}

memory_leaf_capture :: proc(r:^Cleanup_Reader,e:^Catalog_Entry,c:^Memory_Leaf_Capture,m:Memory_Leaf_Mark,id:u64)->(Memory_Leaf,bool) {
    b:=r.b
    idx:=b.index
    now:=memory_leaf_mark(idx,b)
    events:=b.field_events[r.entry]
    if c.failed || b.next_scope!=c.scope+1 || now.fields!=m.fields || now.stores!=m.stores || now.calls!=m.calls ||
       now.paths!=m.paths || now.decisions!=m.decisions ||
       len(events)!=1 || events[0].kind!=.Exit || events[0].previous!=0 || events[0].id!=0 ||
       events[0].guards!=([2]Cleanup_Predicate{GUARD_TRUE,GUARD_TRUE}) || len(events[0].returning)!=0 { return {},false }
    leaf:=Memory_Leaf{identity=id,values=idx.next-c.start,exit_order=events[0].order}
    if leaf.values>LEAF_PARAM-len(c.params) || now.allocations-m.allocations!=now.contexts-m.contexts ||
       now.allocated-m.allocated!=now.allocations-m.allocations { return {},false }
    context.allocator=b.scratch
    leaf.links=c.links[:]
    for &link in leaf.links {
        link={leaf_local_value(c,link[0]),leaf_local_value(c,link[1]),leaf_local_proof(c,link[2])}
    }
    leaf.evidence=slice.clone(idx.evidence[c.proof:])
    for &step in leaf.evidence {
        if step.call!=0 { return {},false }
        step.site=leaf_local_site(c,step.site)
    }
    leaf.allocations=slice.clone(idx.allocations[m.allocations:])
    for &a,i in leaf.allocations {
        event:=idx.context_events[m.contexts+i]
        if event.site!=a.site || event.value!=a.arena || event.call!=0 || !b.allocated_values[a.value] { return {},false }
        if event.kind==.Explicit {
            if event.detail!="context.allocator" && event.detail!="context.temp_allocator" { return {},false }
            if leaf.explicit==nil { leaf.explicit=make([]string,len(leaf.allocations)) }
            leaf.explicit[i]=event.detail
        } else if event.kind!=.Allocate || event.detail!="context.allocator" { return {},false }
        a.site=leaf_local_site(c,a.site)
        a.value=leaf_local_value(c,a.value)
        a.arena=leaf_local_value(c,a.arena)
    }
    leaf.releases=slice.clone(idx.releases[m.releases:])
    if now.snapshots>m.snapshots { leaf.snapshots=make([]Invalidation_Binding,len(leaf.releases)) }
    for &x,i in leaf.releases {
        if x.through!=0 || x.guard!=GUARD_TRUE || x.evidence!=0 { return {},false }
        refs:=idx.invalidation_snapshots[{r.entry,x.site.order}]
        if len(refs)!=int(len(leaf.snapshots)>0) { return {},false }
        if len(refs)>0 {
            s:=&leaf.snapshots[i]
            s^=refs[0]
            if s.input.link!=0 || s.guard!=GUARD_TRUE { return {},false }
            s.evidence=leaf_local_proof(c,s.evidence)
            s.access=leaf_local_proof(c,s.access)
            s.input.storage=leaf_local_value(c,s.input.storage)
        }
        x.site=leaf_local_site(c,x.site)
        x.value=leaf_local_value(c,x.value)
        x.slot=leaf_local_value(c,x.slot)
        x.allocator=leaf_local_value(c,x.allocator)
    }
    if now.snapshots-m.snapshots!=len(leaf.snapshots) { return {},false }
    leaf.aliases=slice.clone(idx.backing_borrows[c.borrow:])
    for &a in leaf.aliases {
        if !a.copy_only || a.parent!=0 || a.local!=0 || a.alternatives!={} || a.guards!={} { return {},false }
        a.site=leaf_local_site(c,a.site)
        a.binding=leaf_local_proof(c,a.binding)
        a.storage=leaf_local_value(c,a.storage)
    }
    leaf.uses=slice.clone(idx.borrow_uses[m.borrows:])
    for &a in leaf.uses {
        if a.link<=c.borrow { return {},false }
        a.link-=c.borrow
        a.site=leaf_local_site(c,a.site)
    }
    leaf.bindings=slice.clone(idx.local_bindings[m.bindings:])
    for &pair in leaf.bindings { pair={leaf_local_value(c,pair[0]),leaf_local_proof(c,pair[1])} }
    scopes:[dynamic][2]int
    for v in c.start+1..=idx.next {
        if scope,ok:=b.local_scopes[v]; ok {
            proof:=0
            for step,i in idx.evidence[c.proof:] { if step.site==scope.declaration { proof=i+1; break } }
            if scope.scope!=b.next_scope || proof==0 { return {},false }
            append(&scopes,[2]int{v-c.start,proof})
        }
    }
    if len(scopes)!=now.scopes-m.scopes { return {},false }
    leaf.scopes=scopes[:]
    leaf.returns=slice.clone(idx.borrow_returns[c.result][:])
    for &x in leaf.returns {
        if x.link!=0 { if x.link<=c.borrow { return {},false }; x.link-=c.borrow }
        x.storage=leaf_local_value(c,x.storage)
        x.site=leaf_local_site(c,x.site)
    }
    pack :: proc(c:^Memory_Leaf_Capture,rows:[]Cleanup_Access)->[]Memory_Leaf_Access {
        packed:=make([]Memory_Leaf_Access,len(rows))
        for a,i in rows {
            if a.contents!=0 || a.kind!=.Value || a.unknown { c.failed=true; break }
            packed[i]=leaf_local_access(c,a.site,a.value,a.slot)
        }
        return packed
    }
    leaf.reads=pack(c,idx.reads[m.reads:])
    leaf.dereferences=pack(c,idx.dereferences[m.derefs:])
    leaf.references=make([]Memory_Leaf_Access,now.refs-m.refs)
    for a,i in idx.reference_accesses[m.refs:] {
        if a.binding!=a.site.binding { return {},false }
        leaf.references[i]=leaf_local_access(c,a.site,0,0)
    }
    if c.failed || !memory_leaf_valid(&leaf,c,e) { return {},false }
    return leaf,true
}

// Promote only admitted slices. String data belongs to the current catalog
// or result arena and lives through publication.
memory_leaf_copy :: proc(x:Memory_Leaf)->Memory_Leaf {
    r:=x
    r.explicit=slice.clone(x.explicit)
    r.aliases=slice.clone(x.aliases)
    r.uses=slice.clone(x.uses)
    r.links=slice.clone(x.links)
    r.evidence=slice.clone(x.evidence)
    r.allocations=slice.clone(x.allocations)
    r.releases=slice.clone(x.releases)
    r.bindings=slice.clone(x.bindings)
    r.scopes=slice.clone(x.scopes)
    r.returns=slice.clone(x.returns)
    r.snapshots=slice.clone(x.snapshots)
    r.reads=slice.clone(x.reads)
    r.dereferences=slice.clone(x.dereferences)
    r.references=slice.clone(x.references)
    return r
}
