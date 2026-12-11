package engine

import "core:mem"
import ast "core:odin/ast"
import "core:reflect"

// The eligibility proof is deliberately closed. Adding a statement or type
// requires accounting for every index AND temporary builder effect it emits.
// Unsupported procedures still enter cleanup_statement in catalog order.
MEMORY_LEAVES :: #config(ODVISER_MEMORY_LEAVES,true)
VERIFY_LEAVES :: #config(ODVISER_VERIFY_LEAVES,false)
MEMORY_LEAF_REVISION :: 3
LEAF_SPACE :: 32*mem.Megabyte

Memory_Leaf :: struct {
    identity:u64,
    values,exit_order:int,
    links:[][3]int, // source, destination, evidence (ordinary Flow only)
    evidence:[]Memory_Evidence_Step,
    allocations:[]Cleanup_Allocation,
    releases:[]Cleanup_Release,
    explicit:[]string, // exact explicit allocator expressions, empty for implicit calls
    aliases:[]Borrow_Link,
    uses:[]Borrow_Observation,
    bindings:[][2]int,
    scopes:[][2]int, // slot and local assignment evidence
    returns:[]Borrow_Return,
    snapshots:[]Invalidation_Binding,
    reads,dereferences,references:[]Memory_Leaf_Access,
}

// Relative start, length, line, column, order, binding, value, slot.
// The admission check rejects overflow before conversion. No graph ID is
// narrowed. A parameter has its own tag and local values are one-based.
Memory_Leaf_Access :: distinct [8]u16
// Formal i occupies LEAF_PARAM-i. Decline capture if that would overlap local IDs.
LEAF_PARAM :: 65532
LEAF_RESULT :: 65534
LEAF_AMBIENT :: 65533
LEAF_TEMP :: 65535
Memory_Leaf_Capture :: struct {
    start,proof,result,ambient,temp,entry,scope,borrow:int,
    params:[]int,
    source:Source_Location,
    links:[dynamic][3]int,
    failed:bool,
}

memory_leaf_link :: proc(c:^Memory_Leaf_Capture,from,to,call,path:int,kind:Cleanup_Edge_Kind,evidence:int) {
    if kind!=.Flow || call!=0 || path!=0 { c.failed=true; return }
    append(&c.links,[3]int{from,to,evidence})
}

memory_leaf_builtin :: proc(e:^Catalog_Entry,x:^ast.Expr,name,arg:string)->bool {
    if x==nil { return false }
    call,ok:=x.derived.(^ast.Call_Expr)
    if !ok || name_of(call.expr)!=name || len(call.args)==0 || name_of(call.args[0])!=arg { return false }
    if len(call.args)==1 { return true }
    if len(call.args)!=2 { return false }
    source:=source_slice(e.file,call.args[1])
    return source=="context.allocator" || source=="context.temp_allocator"
}

memory_leaf_deref :: proc(x:^ast.Expr,pointer:string)->bool {
    if x==nil || pointer=="" { return false }
    d,ok:=x.derived.(^ast.Deref_Expr)
    return ok && name_of(d.expr)==pointer
}

memory_leaf_integer :: proc(x:^ast.Expr,pointer:string,params:[]Parameter,depth:=0)->bool {
    if x==nil || depth>16 { return false }
    x:=ast.unparen_expr(x)
    if memory_leaf_deref(x,pointer) { return true }
    name:=name_of(x)
    if name!="" { for p in params { if name==p.name && p.type_name=="int" { return true } } }
    #partial switch n in x.derived {
    case ^ast.Basic_Lit: return n.tok.kind==.Integer
    case ^ast.Binary_Expr:
        if n.op.text!="*" && n.op.text!="~" && n.op.text!="+" { return false }
        return memory_leaf_integer(n.left,pointer,params,depth+1) && memory_leaf_integer(n.right,pointer,params,depth+1)
    }
    return false
}

// Called only for admission, never to walk an already admitted body.
memory_leaf_shape :: proc(e:^Catalog_Entry)->bool {
    block,ok:=e.body.derived.(^ast.Block_Stmt)
    if !ok || block.label!=nil || len(block.stmts)==0 || len(block.stmts)>512 { return false }
    pointer,result:string
    for p in e.params {
        if p.type_name=="int" { continue }
        if p.type_name!="^int" || pointer!="" { return false }
        pointer=p.name
    }
    if len(e.results)==1 {
        result=e.results[0].type_name
        if result!="int" && result!="^int" { return false }
    }
    formal_pointer:=pointer!=""
    released,returned,alias:=false,false,false
    for stmt,i in block.stmts {
        if stmt==nil { return false }
        #partial switch n in stmt.derived {
        case ^ast.Value_Decl:
            if !n.is_mutable || n.type!=nil || len(n.names)!=1 || len(n.values)!=1 { return false }
            if pointer!="" {
                if released || alias || name_of(n.values[0])!=pointer || name_of(n.names[0])==pointer { return false }
                alias=true
            } else if i!=0 || !memory_leaf_builtin(e,n.values[0],"new","int") { return false }
            pointer=name_of(n.names[0])
            for p in e.params { if p.name==pointer { return false } }
            if pointer=="" || pointer=="_" || pointer=="context" || pointer=="free" || pointer=="new" || pointer=="int" { return false }
        case ^ast.Assign_Stmt:
            if formal_pointer || n.op.text!="=" || len(n.lhs)!=1 || len(n.rhs)!=1 || !memory_leaf_deref(n.lhs[0],pointer) ||
               !memory_leaf_integer(n.rhs[0],pointer,e.params[:]) { return false }
        case ^ast.Defer_Stmt:
            if alias || pointer=="" || n.stmt==nil { return false }
            call,valid:=n.stmt.derived.(^ast.Expr_Stmt)
            if !valid || !memory_leaf_builtin(e,call.expr,"free",pointer) { return false }
            released=true
        case ^ast.Expr_Stmt:
            if alias || pointer=="" || !memory_leaf_builtin(e,n.expr,"free",pointer) { return false }
            released=true
        case ^ast.Return_Stmt:
            if i!=len(block.stmts)-1 || len(n.results)!=1 { return false }
            value:=n.results[0]
            if result=="int" {
                if formal_pointer || !memory_leaf_integer(value,pointer,e.params[:]) { return false }
            } else if result!="^int" || !(pointer!="" && name_of(value)==pointer || memory_leaf_builtin(e,value,"new","int")) { return false }
            returned=true
        case: return false
        }
    }
    return returned==(result!="")
}

memory_leaf_eligible :: proc(r:^Cleanup_Reader,e:^Catalog_Entry)->bool {
    if e.conditional || e.nested_literal || !e.callable || r.guard!=GUARD_TRUE || len(e.params)>LEAF_PARAM || len(e.results)>1 ||
       len(e.results)==1 && !body_unnamed_result(e.results[0].name) { return false }
    seen:map[string]bool
    if len(e.params)>16 { seen=make(map[string]bool,r.b.scratch) }
    for p,i in e.params {
        name:=p.name
        if len(e.params)>16 { if seen[name] { return false }; seen[name]=true }
        if len(e.params)>1 && p.type_name!="int" && p.type_name!="^int" { return false }
        if len(e.params)<=16 { for prev in e.params[:i] { if prev.name==name { return false } } }
        if name=="_" || name=="" || name=="int" || name=="free" || name=="new" || name=="context" { return false }
    }
    b:=r.b
    if b.declarations[e.key]!=r.entry+1 { return false }
    context.allocator=b.scratch
    for name in ([]string{"int","new","free"}) {
        key:=cat(e.package_path,"::",name)
        if key in b.declarations || key in b.inactive_procs || key in b.forwarded_callees || key in b.external_procs { return false }
    }
    return true
}

memory_leaf_body :: proc(r:^Cleanup_Reader,e:^Catalog_Entry,info:Cleanup_Proc,only_resident:=false)->bool {
    when !MEMORY_LEAVES && !VERIFY_LEAVES { return false }
    b:=r.b
    idx:=b.index
    inc:=idx.increment
    pos,exists:=inc.by_entry[r.entry]
    if !exists || !memory_leaf_eligible(r,e) { return false }
    summary:=&inc.current.bodies[pos]
    old:^Memory_Leaf
    if prior:=memory_body_prior(inc,summary); prior!=nil && prior.leaf>0 && prior.leaf<=len(inc.old_leaves) {
        candidate:=&inc.old_leaves[prior.leaf-1]
        if candidate.identity==summary.identity { old=candidate }
    }
    c:=Memory_Leaf_Capture{start=idx.next,proof=len(idx.evidence),source=location(e.body),entry=r.entry,
                           scope=b.next_scope,result=info.result,ambient=info.ambient,temp=info.temp,borrow=len(idx.backing_borrows)}
    c.params=info.params[:]
    if resident:=memory_partition_attach(idx,&c,summary.identity); resident!=nil {
        memory_leaf_replay(r,e,&c,resident,true)
        inc.replayed+=1
        if old!=nil { inc.replayed_links+=len(old.links) } else { inc.resident_only+=1 }
        bench_add(.body_replays,1)
        memory_leaf_keep(inc,summary,resident)
        return true
    }
    if only_resident { return false }
    if old!=nil && !memory_leaf_valid(old,&c,e) { old=nil }
    if old!=nil && !VERIFY_LEAVES && !((VERIFY_GROUPS || VERIFY_CONNECTED) && inc.group_capture!=nil) {
        memory_leaf_replay(r,e,&c,old)
        inc.replayed+=1; inc.replayed_links+=len(old.links)
        bench_add(.body_replays,1); bench_add(.body_replay_links,len(old.links))
        memory_leaf_keep(inc,summary,old)
        return true
    }
    if inc.leaf_bytes>=LEAF_SPACE && (!MEMORY_CONTRIBUTIONS || idx.row_build==nil) || !memory_leaf_shape(e) { return false }
    c.links.allocator=b.scratch
    before:=memory_leaf_mark(idx,b)
    inc.recording=&c
    inc.walked+=1; bench_add(.body_walks,1)
    cleanup_statement(r,e.body)
    inc.recording=nil
    if cleanup_stopping(idx) { return true }
    leaf,ok:=memory_leaf_capture(r,e,&c,before,summary.identity)
    when VERIFY_LEAVES {
        if old!=nil {
            assert(ok && reflect.equal(old^,leaf,true))
            inc.verified+=1; inc.replayed_links+=len(old.links); bench_add(.body_verified,1)
        }
    }
    if ok {
        memory_partition_capture(idx,&c,&leaf,b.scratch)
        if b:=idx.row_build; b!=nil && b.out.producers[len(b.out.producers)-1].partition!=nil {
            memory_leaf_keep(inc,summary,&b.out.producers[len(b.out.producers)-1].partition.record.leaf)
        } else {
            memory_leaf_keep(inc,summary,&leaf,true)
        }
        bench_add(.body_captures,1)
    }
    return true
}

memory_leaf_keep :: proc(inc:^Memory_Increment,summary:^Memory_Body_Summary,leaf:^Memory_Leaf,promote:=false) {
    size:=memory_leaf_size(leaf)
    if size>LEAF_SPACE-inc.leaf_bytes { return }
    context.allocator=mem.dynamic_arena_allocator(&inc.arena)
    inc.leaf_bytes+=size
    bench_add(.body_record_bytes,size)
    bench_add(.body_record_links,len(leaf.links))
    row:=leaf^
    if promote { row=memory_leaf_copy(row) }
    append(&inc.current.leaves,row)
    summary.leaf=len(inc.current.leaves)
}

memory_leaf_size :: proc(leaf:^Memory_Leaf)->int {
    return size_of(Memory_Leaf)+len(leaf.links)*size_of([3]int)+len(leaf.evidence)*size_of(Memory_Evidence_Step)+
          len(leaf.allocations)*size_of(Cleanup_Allocation)+len(leaf.releases)*size_of(Cleanup_Release)+
          (len(leaf.bindings)+len(leaf.scopes))*size_of([2]int)+len(leaf.returns)*size_of(Borrow_Return)+
          len(leaf.explicit)*size_of(string)+len(leaf.aliases)*size_of(Borrow_Link)+len(leaf.uses)*size_of(Borrow_Observation)+
          len(leaf.snapshots)*size_of(Invalidation_Binding)+
          (len(leaf.reads)+len(leaf.dereferences)+len(leaf.references))*size_of(Memory_Leaf_Access)
}
