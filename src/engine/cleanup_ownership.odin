package engine

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:slice"
import ast "core:odin/ast"

// A paired field version travels with the record across the same copy, call
// and return edges as its ordinary members. Setting either member creates
// a new version and inherits the other member from its predecessor.
Memory_Ownership_State :: enum { Owned, Borrowed, Conditional }
Memory_Ownership :: struct {
    state:Memory_Ownership_State,
    field,flag:string,
    site:Cleanup_Site,
    release,slot,call:int,
    steps:[]Memory_Evidence_Step,
    limited,guarded_release,release_disabled,default_flag:bool,
}
Ownership_Rule :: struct { record,field,flag,version:string }
Ownership_Update :: struct {
    payload:int, set_value,set_flag:bool,
    predicate:Cleanup_Predicate, site:Cleanup_Site,
}
Ownership_Out :: struct { output,call,field,marker:int }
Ownership_Read :: struct { base,rule:int, site:Cleanup_Site }
Ownership_Query :: struct { version,rule,release,flag:int, site:Cleanup_Site, positive:bool }
Ownership_Guard_Read :: struct { entry:int, record,name:string }
Ownership_Builder :: struct {
    guard_reads:map[Ownership_Guard_Read]bool,
    rules:[dynamic]Ownership_Rule, by_record:map[string][dynamic]int,
    updates:map[int]Ownership_Update, flags:map[int]Ownership_Read,
    opaque:[dynamic][3]int, // call, marker, field written when a target is unknown
    pending:[dynamic]Ownership_Out, out_flags:map[int]Cleanup_Predicate,
    births:map[int]Cleanup_Predicate,
    actuals:map[[2]int]int, nonnil:map[int]int, destructor_param:map[int]bool,
    values:map[int]Ownership_Read, queries:[dynamic]Ownership_Query,
}

// Discover candidate declarations from control flow. Only an actual release
// indexed under a test of the same receiver confirms a contract. This keeps
// inactive whens and project procedures named like builtins out of the UI.
Ownership_Selector :: struct { base,name:string }
Ownership_Discovery :: struct { flags:[dynamic]Ownership_Selector, pairs:map[[2]Ownership_Selector]bool }

ownership_selector :: proc(x:^ast.Expr) -> (Ownership_Selector,bool) {
    if field,ok:=ast.unparen_expr(x).derived.(^ast.Selector_Expr); ok {
        base:=name_of(field.expr)
        if base!="" { return {base,field.field.name},true }
    }
    return {},false
}
// Only selectors tested as booleans are candidates. A selector used as a
// call argument or compared numerically does not establish this contract.
ownership_test_fields :: proc(d:^Ownership_Discovery,x:^ast.Expr) {
    if x==nil { return }
    if field,ok:=ownership_selector(x); ok { append(&d.flags,field); return }
    #partial switch n in ast.unparen_expr(x).derived {
    case ^ast.Unary_Expr:
        if n.op.text=="!" { ownership_test_fields(d,n.expr) }
    case ^ast.Binary_Expr:
        if n.op.text=="&&" || n.op.text=="||" || n.op.text=="==" || n.op.text=="!=" {
            ownership_test_fields(d,n.left); ownership_test_fields(d,n.right)
        }
    }
}
ownership_exits :: proc(body:^ast.Stmt) -> bool {
    if body==nil { return false }
    #partial switch n in body.derived {
    case ^ast.Return_Stmt: return true
    case ^ast.Block_Stmt: return len(n.stmts)>0 && ownership_exits(n.stmts[len(n.stmts)-1])
    case ^ast.If_Stmt: return ownership_exits(n.body) && ownership_exits(n.else_stmt)
    }
    return false
}
ownership_visit :: proc(visitor:^ast.Visitor,node:^ast.Node) -> ^ast.Visitor {
    if node==nil { return nil }
    d:=(^Ownership_Discovery)(visitor.data)
    #partial switch n in node.derived {
    case ^ast.Proc_Lit: return nil
    case ^ast.Block_Stmt:
        start:=len(d.flags)
        for stmt in n.stmts {
            ast.walk(visitor,stmt)
            if branch,ok:=stmt.derived.(^ast.If_Stmt); ok && ownership_exits(branch.body)!=ownership_exits(branch.else_stmt) {
                ownership_test_fields(d,branch.cond)
            }
        }
        resize(&d.flags,start); return nil
    case ^ast.If_Stmt:
        if n.init!=nil { ast.walk(visitor,n.init) }
        start:=len(d.flags)
        ownership_test_fields(d,n.cond)
        ast.walk(visitor,n.body)
        if n.else_stmt!=nil { ast.walk(visitor,n.else_stmt) }
        resize(&d.flags,start); return nil
    case ^ast.Call_Expr:
        if len(n.args)==0 { return visitor }
        name:=name_of(n.expr)
        if s,ok:=n.expr.derived.(^ast.Selector_Expr); ok { name=s.field.name }
        if name=="delete" || name=="free" {
            if field,ok:=ownership_selector(memory_argument(n.args[0])); ok {
                for flag in d.flags { if flag.base==field.base { d.pairs[{field,flag}]=true } }
            }
        }
    }
    return visitor
}

ownership_discover :: proc(b:^Cleanup_Builder) {
    for &entry,i in b.catalog.entries {
        if i not_in b.procs { continue }
        for pair in memory_body_ownership(b,&entry,i) {
            field,flag:=pair[0],pair[1]
            formal_record:=""
            for p in entry.params { if p.name==field.base { formal_record=cleanup_type_key(b,&entry,p.type_name); break } }
            for record in b.record_declarations {
                if !b.owns[record] || formal_record!="" && formal_record!=record { continue }
                if b.field_identities[cat(record,".",flag.name)]!=CLEANUP_BOOL_TYPE || b.field_text[cat(record,".",field.name)]=="" { continue }
                rule:=Ownership_Rule{record,field.name,flag.name,fmt.aprintf("$ownership(%s,%s)",field.name,flag.name)}
                b.ownership.guard_reads[{i,record,flag.name}]=true
                for param,j in entry.params {
                    if param.name==field.base { b.ownership.destructor_param[b.procs[i].params[j]]=true }
                }
                if slice.contains(b.ownership.rules[:],rule) { continue }
                append(&b.ownership.rules,rule)
            }
        }
    }
    slice.sort_by(b.ownership.rules[:],proc(a,b:Ownership_Rule)->bool {
        return a.record<b.record if a.record!=b.record else a.version<b.version
    })
    for rule,id in b.ownership.rules {
        ids:=b.ownership.by_record[rule.record]; append(&ids,id); b.ownership.by_record[rule.record]=ids
    }
    for rule in b.ownership.rules {
        fields:=b.record_fields[rule.record]
        append(&fields,Cleanup_Record_Member{rule.version,"",true}); b.record_fields[rule.record]=fields
    }
    // These non-nil facts take dense value IDs before any body runs.
    // Bind them in declaration order so a new map seed cannot change slots.
    for &decl,entry in b.catalog.entries {
        info,active:=b.procs[entry]; if !active { continue }
        for p,j in decl.params {
            if len(p.type_name)>0 && p.type_name[0]=='^' && len(b.ownership.by_record[cleanup_type_key(b,&decl,p.type_name)])>0 {
                b.ownership.nonnil[info.params[j]]=cleanup_id(b.index)
            }
        }
    }
}

ownership_read :: proc(r:^Cleanup_Reader,base:int,record,name:string,v:^Cleanup_Value,expr:^ast.Node) {
    rules:=r.b.ownership.by_record[record]
    for id in rules {
        rule:=r.b.ownership.rules[id]
        if name!=rule.flag && name!=rule.field { continue }
        read:=Ownership_Read{base,id,memory_source_site(r,expr,name,0)}
        if name==rule.flag {
            r.b.ownership.flags[v.id]=read
            if r.b.ownership.guard_reads[{r.entry,record,name}] {
                v.predicate=cleanup_decision(&r.b.index.conditions,v.id,GUARD_FALSE,GUARD_TRUE)
            }
        } else { r.b.ownership.values[v.id]=read }
    }
}

ownership_write :: proc(r:^Cleanup_Reader,base:int,record,name:string,v:Cleanup_Value,site:Cleanup_Site,output:=0,call:=0) {
    rules:=r.b.ownership.by_record[record]
    for id in rules {
        rule:=r.b.ownership.rules[id]
        if name!=rule.flag && name!=rule.field { continue }
        previous:=cleanup_field_node(r,base,record,rule.version,false)
        marker:=cleanup_id(r.b.index)
        r.b.ownership.updates[marker]={v.id,name==rule.field,name==rule.flag,v.predicate,site}
        cleanup_link(r.b.index,previous,marker)
        field:=cleanup_field_node(r,base,record,rule.version,true,true)
        if output==0 { cleanup_link(r.b.index,marker,field) }
        else { append(&r.b.ownership.pending,Ownership_Out{output,call,field,marker}) }
    }
}

ownership_finish_outputs :: proc(b:^Cleanup_Builder,field_by_node:map[int]int) {
    idx:=b.index
    for item in b.ownership.pending {
        if len(cleanup_edges(idx.backward,item.output).arcs)==0 { continue }
        guard,known:=b.out_writes[item.output]
        memo:=make(map[Cleanup_Predicate]Cleanup_Predicate,b.scratch)
        guard=cleanup_substitute_guard(b,guard,item.call,&memo) if known else GUARD_UNKNOWN
        fi:=field_by_node[item.field]
        idx.fields[fi].replace=guard==GUARD_TRUE; b.field_write_guards[fi]=guard
        if b.ownership.updates[item.marker].set_flag {
            clear(&memo)
            pred:=cleanup_substitute_guard(b,b.ownership.out_flags[item.output],item.call,&memo)
            update:=b.ownership.updates[item.marker]; update.predicate=pred; b.ownership.updates[item.marker]=update
        }
        cleanup_link(idx,item.marker,item.field)
    }
}

ownership_opaque :: proc(r:^Cleanup_Reader,v:Cleanup_Value,site:Cleanup_Site,call:=0) {
    if !v.pointer { return }
    base,record:=v.id,v.members
    if address:=v.ownership_address; address!=nil { base=address.base; record=address.record }
    rules:=r.b.ownership.by_record[record]
    for id in rules {
        rule:=r.b.ownership.rules[id]
        if address:=v.ownership_address; address!=nil && address.name!=rule.flag && address.name!=rule.field { continue }
        previous:=cleanup_field_node(r,base,record,rule.version,false)
        marker:=cleanup_id(r.b.index)
        r.b.ownership.updates[marker]={set_flag=true,predicate=GUARD_UNKNOWN,site=site}
        cleanup_link(r.b.index,previous,marker)
        field:=cleanup_field_node(r,base,record,rule.version,true,true)
        if call==0 { cleanup_link(r.b.index,marker,field) }
        else { append(&r.b.ownership.opaque,[3]int{call,marker,field}) }
    }
}

ownership_returns :: proc(r:^Cleanup_Reader,v:Cleanup_Value,site:Cleanup_Site) {
    if v.pointer { return }
    rules:=r.b.ownership.by_record[v.members]
    for id in rules {
        rule:=r.b.ownership.rules[id]
        version:=cleanup_field_node(r,v.id,v.members,rule.version,false)
        append(&r.b.ownership.queries,Ownership_Query{version,id,-1,0,site,true})
    }
}

// Substitute one decision without erasing independent branch conditions.
ownership_restrict :: proc(c:^Cleanup_Conditions,p:Cleanup_Predicate,variable:int,truth:bool,memo:^map[Cleanup_Predicate]Cleanup_Predicate) -> Cleanup_Predicate {
    if abs(p)<=1 { return p }
    if previous,ok:=memo^[p]; ok { return previous }
    n:=cleanup_decision_at(c,p)
    if n.variable==variable { return n.high if truth else n.low }
    if n.variable<variable { return p }
    low:=ownership_restrict(c,n.low,variable,truth,memo); high:=ownership_restrict(c,n.high,variable,truth,memo)
    result:=cleanup_decision(c,n.variable,low,high); memo^[p]=result
    return result
}

ownership_release :: proc(r:^Cleanup_Reader,ri:int) {
    idx:=r.b.index; release:=idx.releases[ri]
    read,ok:=r.b.ownership.values[release.value]; if !ok { return }
    rules:=r.b.ownership.by_record[r.b.ownership.rules[read.rule].record]
    for id in rules {
        rule:=r.b.ownership.rules[id]; if rule.field!=r.b.ownership.rules[read.rule].field { continue }
        flag:=cleanup_field_node(r,read.base,rule.record,rule.flag,false)
        if _,ok:=r.b.ownership.flags[flag]; !ok { continue }
        c:=&idx.conditions; memo:=make(map[Cleanup_Predicate]Cleanup_Predicate,r.b.scratch)
        low:=ownership_restrict(c,release.guard,flag,false,&memo); clear(&memo)
        high:=ownership_restrict(c,release.guard,flag,true,&memo)
        if (low==GUARD_FALSE)==(high==GUARD_FALSE) { continue }
        version:=cleanup_field_node(r,read.base,rule.record,rule.version,false)
        append(&r.b.ownership.queries,Ownership_Query{version,id,ri,flag,release.site,low==GUARD_FALSE})
        break
    }
}

Ownership_Frame :: struct { call,outer:int }
Ownership_Part :: struct { marker,frame,length:int }
Ownership_Visit :: struct { node,frame:int, guard:Cleanup_Predicate, value,flag:Ownership_Part, uncertain:bool }
Ownership_Alternative :: struct { value,flag:Ownership_Part, path:[]Cleanup_Edge, uncertain:bool, guard:Cleanup_Predicate }
Ownership_Search :: struct {
    b:^Cleanup_Builder, query:Ownership_Query, call:int,
    frames:[dynamic]Ownership_Frame, intern:map[[2]int]int,
    guards:map[[2]int]Cleanup_Predicate,
    path:[dynamic]Cleanup_Edge, seen:map[Ownership_Visit]bool,
    alternatives:[dynamic]Ownership_Alternative, out:mem.Allocator,
    root_frame,first_row:int,
    result,observation,work:int, found,limited:bool,
    states:bit_set[Memory_Ownership_State],
    residual:Cleanup_Predicate,
}
OWNERSHIP_WORK_LIMIT :: 4096
ownership_frame :: proc(s:^Ownership_Search,call,outer:int) -> int {
    if id,ok:=s.intern[{call,outer}]; ok { return id }
    id:=len(s.frames); append(&s.frames,Ownership_Frame{call,outer}); s.intern[{call,outer}]=id
    return id
}
ownership_guard :: proc(s:^Ownership_Search,p:Cleanup_Predicate,frame:int) -> Cleanup_Predicate {
    if frame==0 || abs(p)<=1 { return p }
    key:=[2]int{frame,int(p)}
    if guard,ok:=s.guards[key]; ok { return guard }
    // This invocation always binds the same actuals. Nested paths can
    // share the rest of the substitution through their common outer frame.
    caller:=s.frames[frame]
    memo:map[Cleanup_Predicate]Cleanup_Predicate
    bound:=cleanup_substitute_guard(s.b,p,caller.call,&memo)
    guard:=ownership_guard(s,bound,caller.outer)
    s.guards[key]=guard
    return guard
}
ownership_step :: proc(steps:^[dynamic]Memory_Evidence_Step,step:Memory_Evidence_Step) {
    if step.site.source.file=="" { return }
    if len(steps^)>0 && steps^[len(steps^)-1]==step { return }
    append(steps,step)
}
ownership_state :: proc(s:^Ownership_Search,flag:Ownership_Part,uncertain:bool,guard:Cleanup_Predicate) -> Memory_Ownership_State {
    if uncertain || guard==GUARD_FALSE { return .Conditional }
    predicate:=ownership_guard(s,s.b.ownership.updates[flag.marker].predicate,flag.frame)
    if !s.query.positive { predicate= -predicate }
    c:=&s.b.index.conditions
    if cleanup_and(c,guard,-predicate)==GUARD_FALSE { return .Owned }
    if cleanup_and(c,guard,predicate)==GUARD_FALSE { return .Borrowed }
    return .Conditional
}
ownership_emit :: proc(s:^Ownership_Search,value,flag:Ownership_Part,state:Memory_Ownership_State,route:[]Cleanup_Edge=nil,partial:=false) {
    residual:=ownership_guard(s,s.residual,s.root_frame)
    context.allocator=s.out
    b:=s.b; idx:=b.index; q:=s.query; rule:=b.ownership.rules[q.rule]
    v:=b.ownership.updates[value.marker]; f:=b.ownership.updates[flag.marker]
    s.found=true; s.states+={state}
    // Project this particular field version along its matched call/return
    // edges. Releases on another invocation cannot reach this seed.
    gate:=0
    disabled:=residual==GUARD_FALSE
    guarded:=q.release>=0 && state!=.Borrowed && !disabled && (residual!=GUARD_TRUE || partial || s.limited)
    if q.release>=0 && state!=.Borrowed && v.payload!=0 && !disabled {
        node:=v.payload
        for j:=value.length-1;j>=0;j-=1 {
            edge:=route[j]
            if edge.call==0 && edge.evidence==0 { continue }
            next:=cleanup_id(idx); cleanup_link(idx,node,next,-edge.call,evidence=edge.evidence); node=next
        }
        gate=cleanup_id(idx); cleanup_link(idx,node,gate,evidence=memory_add_evidence(idx,.Condition,b.ownership.flags[q.flag].site,s.call))
        if state==.Conditional || partial || s.limited {
            idx.uncertain_receiver[gate]=true
            idx.order_guards[{node,gate}]=GUARD_UNKNOWN
        }
        cleanup_link(idx,gate,s.observation)
        local:=gate
        for frame:=s.root_frame;frame!=0;frame=s.frames[frame].outer {
            next:=cleanup_id(idx); cleanup_link(idx,local,next,-s.frames[frame].call); local=next
        }
        if guarded {
            idx.uncertain_receiver[local]=true
        }
        cleanup_link(idx,local,s.result)
    }
    site:=q.site
    if q.release>=0 && s.call!=0 { site=idx.call_sites[s.call] }
    steps:=[dynamic]Memory_Evidence_Step{}
    if s.root_frame!=0 {
        chain:=[dynamic]int{}
        for f:=s.frames[s.root_frame].outer;f!=0;f=s.frames[f].outer { append(&chain,s.frames[f].call) }
        for j:=len(chain)-1;j>=0;j-=1 { call:=chain[j]; ownership_step(&steps,{.Argument,idx.call_sites[call],call}) }
    }
    for depth:=max(flag.length,value.length);depth>=0;depth-=1 {
        if value.length==depth { ownership_step(&steps,{.Field_Store,v.site,0}) }
        if flag.length==depth { ownership_step(&steps,{.Condition,f.site,0}) }
        if depth==0 { break }
        edge:=route[depth-1]
        if edge.evidence!=0 {
            step:=idx.evidence[edge.evidence-1]
            if step.kind==.Return || step.kind==.Result || step.kind==.Argument || step.kind==.Assignment { ownership_step(&steps,step) }
        } else if edge.call!=0 {
            call:=abs(edge.call)
            ownership_step(&steps,{.Result if edge.call>0 else .Argument,idx.call_sites[call],call})
        }
    }
    if q.release<0 { ownership_step(&steps,{.Return,site,0}) }
    else {
        if s.call!=0 { ownership_step(&steps,{.Argument,site,s.call}) }
        guard_site:=b.ownership.flags[q.flag].site
        ownership_step(&steps,{.Condition,guard_site,s.call})
        if state!=.Borrowed && !disabled { ownership_step(&steps,{.Release,q.site,s.call}) }
    }
    slot:=idx.names[cat(rule.record,".",rule.field)]
    condition:=rule.flag if q.positive else cat("!",rule.flag)
    row:=Memory_Ownership{state=state,field=rule.field,flag=condition,site=site,release=q.release,slot=slot,call=s.call,
                          steps=steps[:],limited=s.limited && value.marker==0,guarded_release=guarded,release_disabled=disabled,
                          default_flag=f.set_flag && f.site.source.file==""}
    for old,i in idx.ownership[s.first_row:] {
        if row.state==old.state && row.site==old.site && row.limited==old.limited && slice.equal(row.steps,old.steps) {
            if gate!=0 { idx.ownership_witness[gate]=s.first_row+i+1 }; return
        }
    }
    append(&idx.ownership,row)
    if gate!=0 { idx.ownership_witness[gate]=len(idx.ownership) }
    id:=len(idx.ownership)-1
    index_row :: proc(groups:^map[int][dynamic]int,key,id:int) {
        rows:=groups^[key]; append(&rows,id); groups^[key]=rows
    }
    index_row(&idx.ownership_by_entry,site.entry,id)
    if q.release>=0 && site.entry!=q.site.entry { index_row(&idx.ownership_by_entry,q.site.entry,id) }
    index_row(&idx.ownership_by_slot,slot,id)
}

ownership_walk :: proc(s:^Ownership_Search,node,frame:int,value,flag:Ownership_Part,uncertain:bool,guard:=GUARD_TRUE) {
    if s.work>=OWNERSHIP_WORK_LIMIT || len(s.path)>=128 { s.limited=true; return }
    idx:=s.b.index
    uncertain:=uncertain || idx.uncertain_receiver[node] || idx.fallback[node]
    key:=Ownership_Visit{node,frame,guard,value,flag,uncertain}
    if s.seen[key] { return }
    s.seen[key]=true; s.work+=1
    value,flag:=value,flag
    if update,ok:=s.b.ownership.updates[node]; ok {
        part:=Ownership_Part{node,frame,len(s.path)}
        if update.set_value && value.marker==0 { value=part }
        if update.set_flag && flag.marker==0 { flag=part }
        if value.marker!=0 && flag.marker!=0 {
            append(&s.alternatives,Ownership_Alternative{value,flag,slice.clone(s.path[:]),uncertain,guard}); return
        }
    }
    edges:=cleanup_edges(idx.backward,node)
    bound_input:=false
    if frame!=0 && node in idx.order_field_inputs {
        for arc in edges.arcs { edge:=cleanup_bound(edges,arc); if edge.call== -s.frames[frame].call { bound_input=true; break } }
    }
    for arc in edges.arcs {
        edge:=cleanup_bound(edges,arc)
        if s.work>=OWNERSHIP_WORK_LIMIT { s.limited=true; break }
        if bound_input && edge.call==0 && idx.shared[edge.to] && !idx.uncertain_receiver[edge.to] { continue }
        if choice,ok:=idx.receiver_edges[{edge.to,node}]; ok {
            base:=choice.base
            for f:=frame;f!=0;f=s.frames[f].outer {
                actual,ok:=s.b.ownership.actuals[{s.frames[f].call,base}]
                if !ok { break }; base=actual
            }
            if base in idx.objects && ((base==choice.object)==choice.other) { continue }
        }
        if edge.kind!=.Flow { continue }
        next:=frame
        if edge.call>0 { next=ownership_frame(s,edge.call,frame) }
        else if edge.call<0 && frame!=0 {
            if -edge.call!=s.frames[frame].call { continue }
            next=s.frames[frame].outer
        }
        active:=guard
        if frame==0 && edge.call<0 { active=GUARD_UNKNOWN }
        if branch,ok:=idx.order_guards[{edge.to,node}]; ok {
            active=cleanup_and(&idx.conditions,active,ownership_guard(s,branch,frame))
        }
        if edge.evidence!=0 {
            branch:=idx.evidence[edge.evidence-1].site.guard
            active=cleanup_and(&idx.conditions,active,ownership_guard(s,branch,next if edge.call>0 else frame))
        }
        if active==GUARD_FALSE { continue }
        append(&s.path,edge)
        ownership_walk(s,edge.to,next,value,flag,uncertain,active)
        pop(&s.path)
    }
}

ownership_finish :: proc(b:^Cleanup_Builder) {
    idx:=b.index
    if len(b.ownership.queries)==0 { return }
    for a in idx.allocations { b.ownership.births[a.value]=a.site.guard }
    b.ownership.actuals=cleanup_receiver_operands(b)
    confirmed:=make(map[[2]int]bool,b.scratch)
    queries:=make([dynamic]Ownership_Query,b.scratch)
    for q in b.ownership.queries {
        if q.release>=0 { confirmed[{q.rule,int(q.positive)}]=true; append(&queries,q) }
    }
    for q in b.ownership.queries {
        if q.release>=0 { continue }
        for sign in 0..<2 {
            if confirmed[{q.rule,sign}] { selected:=q; selected.positive=sign==1; append(&queries,selected) }
        }
    }
    callers:=memory_callers(idx)
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena,runtime.heap_allocator(),runtime.heap_allocator())
    defer mem.dynamic_arena_destroy(&arena)
    temp:=mem.dynamic_arena_allocator(&arena)
    out:=context.allocator
    for q in queries {
        calls:=[]int{0}
        result,observation:=0,0
        residual:=GUARD_TRUE
        if q.release>=0 {
            result=cleanup_id(idx); observation=cleanup_id(idx)
            r:=&idx.releases[q.release]
            memo:=make(map[Cleanup_Predicate]Cleanup_Predicate,b.scratch)
            residual=ownership_restrict(&idx.conditions,r.guard,q.flag,q.positive,&memo)
            entries:=callers[q.site.entry]; if len(entries)>0 { calls=entries[:] }
        }
        for call in calls {
            mem.dynamic_arena_reset(&arena)
            context.allocator=temp
            queue:=[dynamic][]int{}
            initial:=[]int{call} if call!=0 else nil
            append(&queue,initial)
            states:bit_set[Memory_Ownership_State]
            for head:=0;head<len(queue);head+=1 {
                chain:=queue[head]
                s:=Ownership_Search{b=b,query=q,call=call,result=result,observation=observation,residual=residual,out=out,first_row=len(idx.ownership)}
                append(&s.frames,Ownership_Frame{})
                frame:=0
                for i:=len(chain)-1;i>=0;i-=1 { frame=ownership_frame(&s,chain[i],frame) }
                s.root_frame=frame
                ownership_walk(&s,q.version,frame,{},{},false,q.site.guard if q.release<0 else GUARD_TRUE)
                skipped:=make(map[int]bool)
                coverage:=make(map[int]Cleanup_Predicate)
                invocation:=GUARD_TRUE
                for f:=frame;f!=0;f=s.frames[f].outer {
                    caller:=s.frames[f]
                    test:=ownership_guard(&s,idx.call_sites[caller.call].guard,caller.outer)
                    invocation=cleanup_and(&idx.conditions,invocation,test)
                }
                for alt in s.alternatives {
                    payload:=b.ownership.updates[alt.value.marker].payload
                    if ownership_state(&s,alt.flag,alt.uncertain,alt.guard)!=.Owned { skipped[payload]=true }
                    prior,ok:=coverage[payload]; if !ok { prior=GUARD_FALSE }
                    coverage[payload]=cleanup_or(&idx.conditions,prior,alt.guard)
                }
                if !s.limited && q.release>=0 && len(chain)>0 {
                    outer:=idx.call_sites[chain[len(chain)-1]].entry
                    more:=callers[outer]
                    specialize:=false
                    if len(more)>0 {
                        for alt in s.alternatives {
                            p:=ownership_guard(&s,b.ownership.updates[alt.flag.marker].predicate,alt.flag.frame)
                            if abs(p)<=1 { continue }
                            var:=cleanup_decision_at(&idx.conditions,p).variable
                            if param,ok:=idx.release_params[var]; ok && param[0]==outer { specialize=true; break }
                        }
                    }
                    if specialize {
                        if len(chain)>=MEMORY_EVIDENCE_CALL_DEPTH || len(queue)+len(more)>64 { s.limited=true }
                        else {
                            for parent in more {
                                extended:=make([]int,len(chain)+1); copy(extended,chain); extended[len(chain)]=parent
                                append(&queue,extended)
                            }
                            continue
                        }
                    }
                }
                for alt in s.alternatives {
                    payload:=b.ownership.updates[alt.value.marker].payload
                    when_live,known:=b.ownership.births[payload]
                    when_live=ownership_guard(&s,when_live,alt.value.frame) if known else GUARD_TRUE
                    reached:=invocation
                    if len(coverage)>1 { reached=cleanup_and(&idx.conditions,reached,coverage[payload]) }
                    partial:=skipped[payload] || cleanup_and(&idx.conditions,when_live,-reached)!=GUARD_FALSE
                    state:=ownership_state(&s,alt.flag,alt.uncertain,alt.guard)
                    ownership_emit(&s,alt.value,alt.flag,state,alt.path,partial)
                }
                if !s.found || s.limited || idx.fallback[q.version] {
                    s.limited=s.limited || idx.points_limited
                    if q.release>=0 {
                        context.allocator=out
                        original:=idx.releases[q.release].value
                        maybe:=cleanup_id(idx); idx.uncertain_receiver[maybe]=true
                        cleanup_link(idx,original,maybe)
                        idx.order_guards[{original,maybe}]=GUARD_UNKNOWN
                        cleanup_link(idx,maybe,result,-call); cleanup_link(idx,maybe,observation)
                        context.allocator=temp
                    }
                    ownership_emit(&s,{},{},.Conditional)
                }
                states+=s.states
            }
            context.allocator=out
            if q.release>=0 && call!=0 {
                decision:=GUARD_UNKNOWN
                if states=={.Owned} { decision=GUARD_TRUE }
                if states=={.Borrowed} { decision=GUARD_FALSE }
                b.boolean_args[{call,q.flag}]=decision if q.positive else -decision
            }
        }
        if q.release>=0 {
            idx.releases[q.release].evidence=result
            idx.ownership_targets[q.release]=observation
        }
    }
}
