package engine

import "core:slice"
import "core:strings"

// Preflight the entire record before reserving any global IDs. A miss
// must leave the ordinary reader at exactly its initial position.
memory_leaf_valid :: proc(x:^Memory_Leaf,c:^Memory_Leaf_Capture,e:^Catalog_Entry)->bool {
    n:=c.source.end_offset-c.source.offset
    if n<=0 || c.source.offset<0 || c.source.end_offset>len(e.file.src) ||
       x.values<0 || x.values>LEAF_PARAM-len(c.params) || x.values>=max(int)-c.start ||
       len(x.evidence)>max(int)-c.proof || x.exit_order<0 || len(x.snapshots)!=0 && len(x.snapshots)!=len(x.releases) ||
       len(x.explicit)!=0 && len(x.explicit)!=len(x.allocations) || len(x.aliases)>max(int)-c.borrow { return false }
    value :: proc(x:^Memory_Leaf,c:^Memory_Leaf_Capture,id:int)->bool {
        return id>=0 && id<=x.values || id<=LEAF_PARAM && id>LEAF_PARAM-len(c.params) && c.params[LEAF_PARAM-id]>0 ||
               id==LEAF_RESULT && c.result>0 || id==LEAF_AMBIENT && c.ambient>0 || id==LEAF_TEMP && c.temp>0
    }
    proof :: proc(x:^Memory_Leaf,id:int)->bool { return id>=0 && id<=len(x.evidence) }
    body:=e.file.src[c.source.offset:c.source.end_offset]
    site :: proc(x:^Memory_Leaf,c:^Memory_Leaf_Capture,body:string,s:Cleanup_Site)->bool {
        p:=s.source
        return s.entry==0 && s.path==0 && s.guard==GUARD_TRUE && p.file=="" &&
               p.offset>=0 && p.end_offset>=p.offset && p.end_offset<=len(body) &&
               p.line>=0 && p.line<=len(body) && p.column>=0 && p.column<=len(body) &&
               body[p.offset:p.end_offset]==s.text && proof(x,s.binding) &&
               value(x,c,s.defer_run.registration) && value(x,c,s.defer_run.execution)
    }
    for a in x.links { if !value(x,c,a[0]) || !value(x,c,a[1]) || !proof(x,a[2]) { return false } }
    for s in x.evidence { if s.call!=0 || !site(x,c,body,s.site) { return false } }
    for a in x.allocations { if !site(x,c,body,a.site) || !value(x,c,a.arena) || a.value<=0 || a.value>x.values { return false } }
    for a in x.releases {
        if !site(x,c,body,a.site) || !value(x,c,a.value) || !value(x,c,a.slot) || !value(x,c,a.allocator) ||
           a.through!=0 || a.evidence!=0 || a.guard!=GUARD_TRUE { return false }
    }
    for a in x.snapshots {
        if a.input.link!=0 || a.guard!=GUARD_TRUE || !value(x,c,a.input.storage) || !proof(x,a.access) || !proof(x,a.evidence) { return false }
    }
    for a in x.aliases {
        if !a.copy_only || a.parent!=0 || a.local!=0 || a.alternatives!={} || a.guards!={} ||
           !site(x,c,body,a.site) || !proof(x,a.binding) || !value(x,c,a.storage) { return false }
    }
    for a in x.uses { if a.link<=0 || a.link>len(x.aliases) || !site(x,c,body,a.site) { return false } }
    for s in x.explicit { if s!="" && s!="context.allocator" && s!="context.temp_allocator" { return false } }
    for a in x.returns { if a.link<0 || a.link>len(x.aliases) || !site(x,c,body,a.site) || !value(x,c,a.storage) { return false } }
    for a in x.bindings { if !value(x,c,a[0]) || !proof(x,a[1]) { return false } }
    for a in x.scopes { if a[0]<=0 || a[0]>x.values || a[1]<=0 || !proof(x,a[1]) { return false } }
    for rows in ([3][]Memory_Leaf_Access{x.reads,x.dereferences,x.references}) {
        for a in rows {
            if int(a[0])+int(a[1])>n || int(a[2])>n || int(a[3])>n ||
               !proof(x,int(a[5])) || !value(x,c,int(a[6])) || !value(x,c,int(a[7])) { return false }
        }
    }
    return true
}

leaf_value :: proc(c:^Memory_Leaf_Capture,id:int)->int {
    switch id {
    case 0: return 0
    case LEAF_RESULT: return c.result
    case LEAF_AMBIENT: return c.ambient
    case LEAF_TEMP: return c.temp
    }
    if id>LEAF_PARAM-len(c.params) { return c.params[LEAF_PARAM-id] }
    return c.start+id
}

leaf_proof :: proc(c:^Memory_Leaf_Capture,id:int)->int { return c.proof+id if id!=0 else 0 }

leaf_site :: proc(c:^Memory_Leaf_Capture,e:^Catalog_Entry,s:Cleanup_Site)->Cleanup_Site {
    s:=s
    s.entry=c.entry
    s.source.file=c.source.file
    if s.source.line==0 { s.source.column+=c.source.column }
    s.source.line+=c.source.line
    s.source.offset+=c.source.offset
    s.source.end_offset+=c.source.offset
    s.text=e.file.src[s.source.offset:s.source.end_offset]
    s.label=s.text if s.label==s.text else strings.clone(s.label)
    s.binding=leaf_proof(c,s.binding)
    s.defer_run={leaf_value(c,s.defer_run.registration),leaf_value(c,s.defer_run.execution)}
    return s
}

memory_leaf_replay :: proc(r:^Cleanup_Reader,e:^Catalog_Entry,c:^Memory_Leaf_Capture,x:^Memory_Leaf,attached:=false) {
    b:=r.b
    idx:=b.index
    idx.next+=x.values
    b.next_scope+=1
    for s in x.evidence {
        step:=s
        step.site=leaf_site(c,e,s.site)
        append(&idx.evidence,step)
    }
    for a,i in x.allocations {
        a:=a
        a.value=leaf_value(c,a.value)
        a.arena=leaf_value(c,a.arena)
        a.site=leaf_site(c,e,a.site)
        append(&idx.allocations,a)
        if b.allocated_values==nil { b.allocated_values=make(map[int]bool,b.work) }
        b.allocated_values[a.value]=true
        ev:=Allocator_Context_Event{.Allocate,a.site,a.arena,"context.allocator",0}
        if len(x.explicit)>0 && x.explicit[i]!="" { ev.kind=.Explicit; ev.detail=strings.clone(x.explicit[i]) }
        append(&idx.context_events,ev)
    }
    for a in x.aliases {
        a:=a
        a.site=leaf_site(c,e,a.site)
        a.storage=leaf_value(c,a.storage)
        a.binding=leaf_proof(c,a.binding)
        append(&idx.backing_borrows,a)
    }
    for a in x.uses { append(&idx.borrow_uses,Borrow_Observation{c.borrow+a.link,leaf_site(c,e,a.site)})
    }
    for a in x.bindings { append(&idx.local_bindings,[2]int{leaf_value(c,a[0]),leaf_proof(c,a[1])}) }
    for a in x.scopes { b.local_scopes[leaf_value(c,a[0])]={b.next_scope,idx.evidence[leaf_proof(c,a[1])-1].site} }
    for a,i in x.releases {
        a:=a
        a.site=leaf_site(c,e,a.site)
        a.value=leaf_value(c,a.value)
        a.slot=leaf_value(c,a.slot)
        a.allocator=leaf_value(c,a.allocator)
        append(&idx.releases,a)
        if len(x.snapshots)>0 {
            rows:=slice.clone(x.snapshots[i:i+1])
            for &s in rows {
                s.input.storage=leaf_value(c,s.input.storage)
                s.evidence=leaf_proof(c,s.evidence)
                s.access=leaf_proof(c,s.access)
            }
            idx.invalidation_snapshots[{c.entry,a.site.order}]=rows
        }
    }
    for a in x.returns {
        a:=a
        a.site=leaf_site(c,e,a.site)
        a.storage=leaf_value(c,a.storage)
        if a.link!=0 { a.link+=c.borrow }
        rows:=idx.borrow_returns[c.result]
        append(&rows,a)
        idx.borrow_returns[c.result]=rows
    }
    if !attached {
        for a in x.links { cleanup_link(idx,leaf_value(c,a[0]),leaf_value(c,a[1]),evidence=leaf_proof(c,a[2])) }
    }
    for rows,i in ([3][]Memory_Leaf_Access{x.reads,x.dereferences,x.references}) {
        for a in rows {
            p:=Source_Location{offset=int(a[0]),end_offset=int(a[0])+int(a[1]),line=int(a[2]),column=int(a[3])}
            text:=e.file.src[c.source.offset+p.offset:c.source.offset+p.end_offset]
            s:=leaf_site(c,e,{source=p,order=int(a[4]),binding=int(a[5]),guard=GUARD_TRUE,label=text})
            access:=Cleanup_Access{site=s,value=leaf_value(c,int(a[6])),slot=leaf_value(c,int(a[7]))}
            switch i {
            case 0: append(&idx.reads,access)
            case 1: append(&idx.dereferences,access)
            case 2: append(&idx.reference_accesses,Invalidation_Access{s.binding,s})
            }
        }
    }
    r.order^=x.exit_order
    cleanup_field_event(r,.Exit,0)
}
