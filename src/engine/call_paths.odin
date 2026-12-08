package engine

import "core:mem"
import "base:runtime"

Call_Path_Mode :: enum { Outgoing, Incoming, Between }
Call_Site :: struct { relation, caller, output_index, input_index:int }
Call_Path_Map :: struct {
    graph:Graph,
    relations:[]Relation,
    entries:map[Id]int,
    // A link is one occurrence, including parallel calls on the same line.
    sites:map[Id]Call_Site,
    destination_name:string,
    found:bool,
    hops:int,
}

call_path_procedure :: proc(entry:^Catalog_Entry) -> bool {
    return entry!=nil && (entry.kind==.Procedure || entry.kind==.Foreign && entry.value!=nil)
}

Call_Path_Edge :: struct { caller,callee,relation:int }

// Resolve the caller by declaration and source range. Platform-specific
// declarations can share a key, and display names can repeat across packages.
index_call_edges :: proc(c:^Catalog,options:Projection_Options) -> (edges:[dynamic]Call_Path_Edge,outgoing:[][dynamic]int) {
    entries:=make(map[string][dynamic]int)
    for &entry,i in c.entries {
        if !call_path_procedure(&entry) || !projection_entry_visible(c,&entry,options) { continue }
        variants:=entries[entry.key]
        append(&variants,i)
        entries[entry.key]=variants
    }
    outgoing=make([][dynamic]int,len(c.entries))
    for &r,ri in c.relations {
        if r.kind!=.Call || r.nested_procedure { continue }
        caller,callee:=-1,-1
        callers:=entries[r.from_key]
        for i in callers {
            s:=c.entries[i].source
            if s.file==r.source.file && s.offset<=r.source.offset && r.source.end_offset<=s.end_offset { caller=i; break }
        }
        if caller<0 { continue }
        if !r.unresolved {
            targets:=entries[r.to_key]
            for i in targets { if c.entries[i].active { callee=i; break } }
            if callee<0 { continue }
        }
        append(&outgoing[caller],len(edges))
        append(&edges,Call_Path_Edge{caller,callee,ri})
    }
    return
}

call_path_map :: proc(c:^Catalog, mode:Call_Path_Mode, origin:int, target:int, options:Projection_Options,idx:^Cleanup_Index=nil) -> Call_Path_Map {
    if c==nil || origin<0 || origin>=len(c.entries) || !call_path_procedure(&c.entries[origin]) { return {} }
    if mode==.Between && (target<0 || target>=len(c.entries) || !call_path_procedure(&c.entries[target])) { return {} }
    // A worker is passed as a value, so it has no ordinary call relation.
    // Add launch edges only to this projection, never to the shared catalog.
    local:=c^
    if idx!=nil {
        for row in idx.indirect {
            if row.mode!=.Thread { continue }
            site:=idx.call_sites[row.call]
            targets:=idx.call_targets[row.call]
            for worker in targets {
                if len(local.relations)==len(c.relations) {
                    local.relations={}; append(&local.relations,..c.relations[:])
                }
                append(&local.relations,Relation{kind=.Call,from_key=c.entries[site.entry].key,to_key=c.entries[worker].key,
                    label=cat("Worker · ",c.entries[worker].name),source=site.source,conditional=site.guard!=GUARD_TRUE || len(targets)>1})
            }
        }
    }
    c:=&local
    output:=context.allocator
    scratch:mem.Dynamic_Arena
    mem.dynamic_arena_init(&scratch,runtime.heap_allocator(),runtime.heap_allocator()); defer mem.dynamic_arena_destroy(&scratch)
    context.allocator=mem.dynamic_arena_allocator(&scratch)
    edges,outgoing:=index_call_edges(c,options)
    placed:=make(map[int]Vec2)
    order:[dynamic]int
    place :: proc(order:^[dynamic]int, positions:^map[int]Vec2, id:int, x,y:int) {
        if _,ok:=positions^[id]; ok { return }
        positions^[id]={f32(x)*380,f32(y)*165}; append(order,id)
    }
    place(&order,&placed,origin,0,0)
    show:[dynamic]int
    found:=false; hops:=0
    if mode==.Between {
        parent:=make(map[int]int)
        depth:=make([]int,len(c.entries))
        queue:[dynamic]int; append(&queue,origin); parent[origin]=origin
        for head:=0; head<len(queue); head+=1 {
            if _,done:=parent[target]; done { break }
            for ei in outgoing[queue[head]] {
                edge:=edges[ei]; if edge.callee<0 { continue }
                if _,seen:=parent[edge.callee]; seen { continue }
                parent[edge.callee]=edge.caller
                depth[edge.callee]=depth[edge.caller]+1
                append(&queue,edge.callee)
            }
        }
        keep:=make([]bool,len(c.entries))
        keep[origin]=true
        _,found=parent[target]
        if found {
            hops=depth[target]
            for at:=target; !keep[at]; at=parent[at] { keep[at]=true }
        } else {
            // A failed search can stop at an indirect call several hops from
            // the origin. Keep the known prefixes leading to those call sites.
            for caller in queue {
                for ei in outgoing[caller] {
                    if edges[ei].callee>=0 { continue }
                    for at:=caller; !keep[at]; at=parent[at] { keep[at]=true }
                    break
                }
            }
        }
        rows:=make(map[int]int)
        last_column:=0
        for caller in queue {
            if !keep[caller] { continue }
            column:=depth[caller]
            place(&order,&placed,caller,column,rows[column])
            rows[column]+=1
            last_column=max(last_column,column)
        }
        if !found {
            column:=last_column+1
            place(&order,&placed,target,column,0)
            rows[column]=1
        }
        for caller in queue {
            if !keep[caller] { continue }
            for ei in outgoing[caller] {
                callee:=edges[ei].callee
                if callee<0 {
                    column:=depth[caller]+1
                    place(&order,&placed,-ei-1,column,rows[column])
                    rows[column]+=1
                } else if !keep[callee] || callee==origin || parent[callee]!=caller { continue }
                append(&show,ei)
            }
        }
    } else {
        neighbors:=make(map[int]bool)
        for edge,ei in edges {
            other:=edge.callee; column:=1
            if mode==.Incoming {
                if edge.callee!=origin && !(edge.caller==origin && edge.callee<0) { continue }
                if edge.callee==origin { other=edge.caller; column= -1 }
            } else if edge.caller!=origin { continue }
            if other<0 { other= -ei-1 }
            if !neighbors[other] { place(&order,&placed,other,column,len(neighbors)); neighbors[other]=true }
            append(&show,ei)
        }
    }
    context.allocator=output
    result:=Call_Path_Map{found=found,hops=hops,sites=make(map[Id]Call_Site),relations=c.relations[:]}
    if mode==.Between { result.destination_name=cat(c.entries[target].package_name,".",c.entries[target].name) }
    p:=new_project()
    g:=&result.graph; g.id=new_id(&p); g.name="Call paths"; g.zoom=1; g.read_only=true
    nodes:=make(map[int]int,mem.dynamic_arena_allocator(&scratch))
    for id in order {
        _=create_node(&p,g,.Source,0,placed[id]); idx:=len(g.nodes)-1; nodes[id]=idx
        n:=&g.nodes[idx]
        result.entries[n.id]=id
        if id>=0 {
            entry:=&c.entries[id]
            n.callee=entry.key; n.name=entry.name; n.import_alias=entry.package_name
            n.type_name="Procedure"; n.value=entry.signature; n.source=entry.source
        } else {
            rel:=&c.relations[edges[-id-1].relation]
            n.name=rel.label; n.type_name="Unresolved call"; n.operation="Unresolved call"; n.value=rel.label; n.source=rel.source
        }
    }
    for ei in show {
        edge:=edges[ei]; rel:=&c.relations[edge.relation]
        from:=&g.nodes[nodes[edge.caller]]
        to:=&g.nodes[nodes[edge.callee if edge.callee>=0 else -ei-1]]
        link:=Link{id=new_id(&p),from_node=from.id,to_node=to.id,broken=rel.unresolved || rel.conditional}
        result.sites[link.id]={edge.relation,edge.caller,len(from.outputs),len(to.inputs)}
        link.from_socket=add_socket(&p,&from.outputs,"calls","?")
        link.to_socket=add_socket(&p,&to.inputs,"in","?")
        append(&g.links,link)
    }
    return result
}
