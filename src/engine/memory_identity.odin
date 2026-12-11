package engine

import "base:runtime"
import "core:mem"
import "core:strings"

// Ordinals are relative to an owner and a namespace. These are cursors
// into append-only production streams, never handles to previously solved
// facts. Value slots include parameters, results, calls, object/field nodes,
// allocator handles, globals, synthetic storage and temporary linker endpoints.
// Evidence IDs are one-based, predicate magnitudes start at two, other event
// streams are zero-based. The solver owns the current generation's tables.
Memory_Local_Space :: enum { Evidence, Path, Decision, Allocation, Release, Field, Context, Indirect, Borrow }
Memory_Local_Bases :: [Memory_Local_Space]int
memory_local_bases :: proc(idx:^Cleanup_Index)->Memory_Local_Bases {
    return {
        .Evidence=len(idx.evidence), .Path=len(idx.paths), .Decision=len(idx.conditions.nodes),
        .Allocation=len(idx.allocations), .Release=len(idx.releases), .Field=len(idx.fields),
        .Context=len(idx.context_events), .Indirect=len(idx.indirect),
        .Borrow=len(idx.backing_borrows),
    }
}

// The producer index is scoped to this image. Resolve its exact witness
// before crossing images. Look up older owners only on crossing references.
Memory_Local_Ref :: struct { space:Memory_Local_Space, producer,ordinal:int }
memory_local_ref :: proc(image:^Memory_Row_Image,space:Memory_Local_Space,index:int)->(Memory_Local_Ref,bool) {
    ps:=image.producers[:]
    if index<0 || image.frozen && index>=image.end[space] || len(ps)==0 || index<ps[0].base[space] { return {},false }
    owner:=len(ps)-1
    if index<ps[owner].base[space] {
        lo,hi:=0,owner
        for lo+1<hi {
            mid:=lo+(hi-lo)/2
            if ps[mid].base[space]<=index { lo=mid } else { hi=mid }
        }
        owner=lo
    }
    return {space,owner,index-ps[owner].base[space]},true
}

// Both IDs are normalized table indices, so subtraction cannot wrap.
// Earlier producers may supply crossing evidence (including call arguments).
// It remains a freshly emitted reference, never a reason to trust old facts.
memory_local_matches :: proc(b:^Memory_Row_Build,space:Memory_Local_Space,current,old:int)->bool {
    if old<0 || current<0 { return false }
    // Low-level graph tests can supply opaque annotations with no index.
    if old>=b.old.end[space] { return old==current }
    ref,ok:=memory_local_ref(b.out,space,current)
    if !ok { return false }
    n:=b.matches[ref.producer]
    if n==0 { return false }
    base:=b.old.producers[n-1].base[space]
    end:=b.old.producers[n].base[space] if n<len(b.old.producers) else b.old.end[space]
    return old>=base && old<end && old-base==ref.ordinal
}

// Qualified declaration plus exact local version. The digest in Memory_Row_Key
// is only a bucket selector. None of these strings may borrow the old catalog.
Memory_Row_Identity :: struct {
    name,signature,declared,version,foreign_link:string,
    kind:Catalog_Kind,
    active,conditional,project,test,foreign_abi,callable:bool,
}
Memory_Row_Name :: struct { key,signature:string }

memory_row_identity :: proc(b:^Memory_Row_Build,e:^Catalog_Entry,kind:Memory_Row_Kind)->Memory_Row_Identity {
    if e==nil { return {} }
    a:=mem.dynamic_arena_allocator(b.out.arena)
    // A unique declaration's later body/initializer has the same catalog
    // witness. Keep an ordinal, since the producer vector can move.
    key:=Memory_Row_Name{e.key,e.signature}
    if n:=b.names[key]; n<0 && (kind==.Body || kind==.Initializer) {
        id:=b.out.producers[-n-1].identity
        if kind==.Body {
            id.version=strings.clone(source_slice(e.file,e.body),a)
            b.out.identity_bytes+=len(id.version)
            bench_add(.row_witness_bytes,len(id.version))
        }
        return id
    } else if n==1 && kind==.Declaration { b.names[key]= -len(b.out.producers)-1 }
    declared:=source_slice(e.file,e.declared_type)
    version:string
    if kind==.Body { version=source_slice(e.file,e.body) }
    else if e.kind!=.Procedure { version=source_slice(e.file,e.value) }
    bench_add(.row_witness_bytes,len(e.key)+len(e.signature)+len(declared)+len(version)+len(e.foreign_link_name))
    b.out.identity_bytes+=len(e.key)+len(e.signature)+len(declared)+len(version)+len(e.foreign_link_name)
    return {strings.clone(e.key,a),strings.clone(e.signature,a),strings.clone(declared,a),strings.clone(version,a),strings.clone(e.foreign_link_name,a),
            e.kind,e.active,e.conditional,e.project_source,e.test_file,e.foreign_c_abi,e.callable}
}

// A row can use a single translation for each of four distinct namespaces.
// to is always positive. Call magnitude is a value ID and its sign encodes
// direction. Path and evidence zero mean absent. Never translate a sentinel.
Cleanup_Shift :: struct { value,call,path,evidence:int }
Cleanup_Shift_Page :: [len(Cleanup_Graph_Page)]^Cleanup_Shift
Cleanup_Bindings :: struct { pages:[dynamic]^Cleanup_Shift_Page }
Cleanup_Edges :: struct { arcs:[]Cleanup_Arc, shift:^Cleanup_Shift }

cleanup_shift :: #force_inline proc(table:^Cleanup_Bindings,id:int)->^Cleanup_Shift {
    if table==nil { return nil }
    page:=id/len(Cleanup_Shift_Page)
    if page>=len(table.pages) || table.pages[page]==nil { return nil }
    return table.pages[page][id%len(Cleanup_Shift_Page)]
}

cleanup_bound :: #force_inline proc(row:Cleanup_Edges,arc:Cleanup_Arc)->Cleanup_Edge {
    edge:=cleanup_expand(arc)
    if s:=row.shift; s!=nil {
        edge.to+=s.value
        if edge.call>0 { edge.call+=s.call } else if edge.call<0 { edge.call-=s.call }
        if edge.path!=0 { edge.path+=s.path }
        if edge.evidence!=0 { edge.evidence+=s.evidence }
    }
    return edge
}

cleanup_at :: #force_inline proc(row:Cleanup_Edges,i:int)->Cleanup_Edge {
    return cleanup_bound(row,row.arcs[i])
}

// All subtractands are nonnegative and fit int. Comparing deltas avoids
// adding a possibly inapplicable first-arc shift to an unmatched later arc.
memory_row_delta :: proc(raw,current:Cleanup_Edge)->(Cleanup_Shift,bool) {
    if raw.kind!=current.kind || raw.to<=0 || current.to<=0 ||
       raw.call==min(int) || current.call==min(int) || (raw.call<0)!=(current.call<0) ||
       (raw.call==0)!=(current.call==0) || (raw.path==0)!=(current.path==0) ||
       (raw.evidence==0)!=(current.evidence==0) || min(raw.path,current.path,raw.evidence,current.evidence)<0 {
        return {},false
    }
    return {current.to-raw.to,abs(current.call)-abs(raw.call),current.path-raw.path,current.evidence-raw.evidence},true
}

memory_row_set_shift :: proc(b:^Memory_Row_Build,g:^Cleanup_Graph,direction,id:int,delta:Cleanup_Shift) {
    start:=bench_now(); defer bench_end(.row_shift,start)
    a:=mem.dynamic_arena_allocator(b.out.arena)
    if g.bindings==nil {
        g.bindings=new(Cleanup_Bindings,a)
        g.bindings.pages.allocator=a
        b.out.bindings[direction]=g.bindings
    }
    pages:=&g.bindings.pages
    i:=id/len(Cleanup_Shift_Page)
    if i>=len(pages^) { resize(pages,i+1) }
    if pages^[i]==nil {
        pages^[i]=new(Cleanup_Shift_Page,a)
        bench_add(.row_translation_bytes,size_of(Cleanup_Shift_Page))
        b.out.identity_bytes+=size_of(Cleanup_Shift_Page)
    }
    shift:=b.shifts[delta]
    if shift==nil {
        shift=new(Cleanup_Shift,a); shift^=delta
        b.shifts[delta]=shift
        bench_add(.row_translation_bytes,size_of(Cleanup_Shift))
        b.out.identity_bytes+=size_of(Cleanup_Shift)
    }
    pages^[i][id%len(Cleanup_Shift_Page)]=shift
}

// A later supporter may invalidate a previously matching prefix. Detach
// into current-generation coordinates before allowing ordinary append.
memory_row_detach :: proc(g:^Cleanup_Graph,id:int,b:^Memory_Row_Build,d:int) {
    s:=cleanup_shift(g.bindings,id)
    if s==nil { return }
    row:=cleanup_graph_row(g,id)
    old:=Cleanup_Edges{row.buffer[:row.count],s}
    row.buffer=memory_row_buffer(b,d,id,row.count+1,g.allocator)
    for arc,i in old.arcs { row.buffer[i]=cleanup_arc(cleanup_bound(old,arc),g.allocator) }
    g.bindings.pages[id/len(Cleanup_Shift_Page)][id%len(Cleanup_Shift_Page)]=nil
}

memory_row_namespace :: proc(b:^Memory_Row_Build,c:^Catalog) {
    if c==nil { return }
    b.names=make(map[Memory_Row_Name]int,len(c.entries),b.scratch)
    estimate:=len(c.entries)+3
    for &e in c.entries {
        b.names[{e.key,e.signature}]+=1
        if e.project_source && e.active && (e.kind==.Global || e.kind==.Constant || e.kind==.Procedure && e.body!=nil) { estimate+=1 }
    }
    reserve(&b.out.producers,estimate)
}

memory_row_arena :: proc(backing:^Bench_Backing,c:^Catalog)->^mem.Dynamic_Arena {
    heap:=runtime.heap_allocator()
    arena:=new(mem.Dynamic_Arena,heap)
    a:=bench_backing(backing)
    // The default out-of-band threshold allocates each 24 KiB reader
    // page separately. Group pages with the same retirement boundary.
    // Keep the normal small first block for small projects and fixtures.
    if c!=nil && len(c.entries)>=len(Cleanup_Graph_Page) {
        page :: size_of(Cleanup_Graph_Page)
        mem.dynamic_arena_init(arena,a,a,block_size=32*page,out_band_size=page+1)
    } else { mem.dynamic_arena_init(arena,a,a) }
    return arena
}
