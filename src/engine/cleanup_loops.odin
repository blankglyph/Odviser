package engine

import "core:fmt"
import "core:mem"
import "core:strconv"
import "core:strings"
import ast "core:odin/ast"

// A finite prefix gives different executions of an allocation expression
// different value IDs. The tail has one set of transfer edges; its back edge
// feeds the header, so ordinary graph reachability closes over later visits.
MEMORY_LOOP_PREFIX :: 2
MEMORY_LOOP_EXACT :: 4
MEMORY_LOOP_NESTED_ROOM :: 16
Loop_Integer :: struct { value:int, known:bool }
Loop_Integer_Choice :: struct { yes,no:Loop_Integer, guard:Cleanup_Predicate }
loop_bound_test :: proc(idx:^Cleanup_Index,op:string,current:Loop_Integer,upper:Cleanup_Value) -> Cleanup_Predicate {
    c:=upper.integer_choice
    if c.yes.known && c.no.known {
        yes:=loop_integer_binary(op,current,c.yes).predicate
        no:=loop_integer_binary(op,current,c.no).predicate
        return cleanup_choose(&idx.conditions,c.guard,yes,no)
    }
    return loop_integer_binary(op,current,upper.integer).predicate
}
Memory_Loop_Key :: struct { source:Source_Location, parent:int }
Memory_Iteration :: struct {
    loop:Memory_Loop_Key,
    number:int,
    summary,optional,partial_traversal:bool,
    trip,range_parent:int, // cardinality test and provenance of a nested range
    first_value:int,       // values created on entry or later are fresh on re-entry
    back_guard:Cleanup_Predicate,
}
loop_optional_site :: proc(idx:^Cleanup_Index,site:Cleanup_Site) -> bool {
    for visit:=idx.paths[site.path].iteration;visit!=0;visit=idx.iterations[visit].loop.parent {
        if idx.iterations[visit].optional { return true }
    }
    return false
}
Memory_Loop :: struct { visits:[dynamic]int, exits:[dynamic]int, summarized:bool, entry:int }

loop_integer_literal :: proc(n:^ast.Basic_Lit) -> Loop_Integer {
    if n.tok.kind!=.Integer { return {} }
    return loop_integer_text(n.tok.text)
}
loop_integer_text :: proc(text:string) -> Loop_Integer {
    // Parse in a wider type. Long constants outside this small integer domain
    // stay unknown, including literals that would wrap the parser itself.
    digits:=0
    for c in text { if c!='_' { digits+=1 } }
    bound:=128 if strings.has_prefix(text,"0b") else 42 if strings.has_prefix(text,"0o") else 32
    if digits>bound { return {} }
    value,ok:=strconv.parse_u128(text)
    if !ok || value>u128(max(int)) { return {} }
    return {int(value),true}
}
loop_operand :: proc(r:^Cleanup_Reader,x:^ast.Expr) -> Loop_Integer {
    if x==nil { return {} }
    #partial switch n in ast.unparen_expr(x).derived {
    case ^ast.Basic_Lit: return loop_integer_literal(n)
    case ^ast.Ident: return r.values[r.names[n.name]].value.integer
    case ^ast.Unary_Expr: if n.op.text=="-" { return loop_integer_binary("-",{0,true},loop_operand(r,n.expr)).integer }
    }
    return {}
}
loop_integer_binary :: proc(op:string,a,b:Loop_Integer) -> Cleanup_Value {
    if !a.known || !b.known { return {} }
    x,y:=i128(a.value),i128(b.value)
    z:i128; test:bool
    switch op {
    case "+","-":
        z=x+y if op=="+" else x-y
        if z>=i128(min(int)) && z<=i128(max(int)) { return {integer={int(z),true}} }
        return {}
    case "<": test=x<y
    case ">": test=x>y
    case "<=": test=x<=y
    case ">=": test=x>=y
    case "==": test=x==y
    case "!=": test=x!=y
    case: return {}
    }
    return {predicate=GUARD_TRUE if test else GUARD_FALSE}
}

Loop_Range :: struct { count:int, first:Loop_Integer, interval:^ast.Binary_Expr }
loop_interval :: proc(expr:^ast.Expr) -> ^ast.Binary_Expr {
    if binary,ok:=ast.unparen_expr(expr).derived.(^ast.Binary_Expr); ok && (binary.op.text=="..<" || binary.op.text=="..=" || binary.op.text=="..") { return binary }
    return nil
}
loop_range :: proc(r:^Cleanup_Reader,n:^ast.Range_Stmt) -> Loop_Range {
    expr:=ast.unparen_expr(n.expr)
    if binary:=loop_interval(expr); binary!=nil {
        lo:=cleanup_expr(r,binary.left).integer
        result:=Loop_Range{count= -1,first=lo,interval=binary}
        // Odin evaluates the upper endpoint at every header, including after
        // continue. Only a literal endpoint supplies a fixed trip count here.
        if literal,ok:=ast.unparen_expr(binary.right).derived.(^ast.Basic_Lit); ok {
            hi:=loop_integer_literal(literal)
            if lo.known && hi.known {
                count:=i128(hi.value)-i128(lo.value)
                if binary.op.text!="..<" { count+=1 }
                if count<=i128(max(int)) { result.count=int(max(count,0)) }
            }
        }
        return result
    }
    if lit,ok:=expr.derived.(^ast.Comp_Lit); ok && lit.type!=nil {
        if array,ok:=lit.type.derived.(^ast.Array_Type); ok {
            if size:=loop_operand(r,array.len); size.known && size.value>=0 { return {count=size.value} }
            if array.len==nil {
                for el in lit.elems { if _,keyed:=el.derived.(^ast.Field_Value); keyed { return {count= -1} } }
                return {count=len(lit.elems)}
            }
        }
    }
    return {count= -1}
}
loop_range_bind :: proc(r:^Cleanup_Reader,n:^ast.Range_Stmt,range:Loop_Range,container:Cleanup_Value,iteration:int,summary:bool) {
    for expr,i in n.vals {
        val:=expr
        if ref,ok:=val.derived.(^ast.Unary_Expr); ok && ref.op.text=="&" { val=ref.expr }
        name:=name_of(val)
        if name=="" || name=="_" { continue }
        element:=Cleanup_Value{}
        if range.interval==nil && (i==0 || container.is_map) {
            index:=Loop_Integer{}
            if !summary && i==0 && len(container.fixed_elements)>0 {
                index={range.count-iteration if n.reverse else iteration-1,true}
            }
            element=cleanup_element(r,container,key=container.is_map && i==0,source=expr,index=index,all=true)
            if val==expr { element=cleanup_record_copy(r,element) }
            element.range_visit=r.b.index.paths[r.path].iteration
            r.b.index.range_values[element.id]=element.range_visit
        }
        if element.id==0 { element.id=cleanup_id(r.b.index) }
        if !summary && !container.is_map && (range.interval!=nil || i==1 && container.element_type!="" && (!n.reverse || range.count>=0)) {
            ordinal:=iteration-1
            if n.reverse { ordinal=range.count-iteration }
            if i==0 { element.integer=loop_integer_binary("+",range.first,{ordinal,true}).integer }
            else { element.integer={ordinal,true} }
        }
        slot:=cleanup_id(r.b.index); r.names[name]=slot
        r.values[slot]={value=element,site=cleanup_site(r,val,name)}
    }
}

// Widen only the carried predicate. The finite prefix, source evidence and
// storage versions remain available when deeply nested joins grow too large.
loop_widen_guard :: proc(r:^Cleanup_Reader,guard:Cleanup_Predicate) -> Cleanup_Predicate {
    idx:=r.b.index
    visit:=idx.paths[r.path].iteration
    if visit==0 || abs(guard)<=1 || idx.conditions.sizes[int(abs(guard))-2]<=64 { return guard }
    idx.widened_loops[idx.iterations[visit].loop]=true
    return GUARD_UNKNOWN
}

cleanup_loop_exit :: proc(joined:^Cleanup_Reader,arrived:^Cleanup_Reader) {
    if arrived==nil || arrived.terminated || arrived.guard==GUARD_FALSE { return }
    joined.joining_loop=true
    cleanup_resume(joined,arrived)
    joined.joining_loop=false
}
memory_loop_site :: proc(idx:^Cleanup_Index,site:Cleanup_Site) -> Memory_Loop_Key {
    if site.path==0 { return {site.source,0} }
    return {site.source,idx.paths[site.path].iteration}
}
memory_iteration_title :: proc(idx:^Cleanup_Index,site:Cleanup_Site) -> string {
    return memory_visit_title(idx,memory_loop_site(idx,site).parent)
}
memory_visit_title :: proc(idx:^Cleanup_Index,iteration:int) -> string {
    visit:=iteration
    if visit==0 { return "" }
    label:=""
    for visit!=0 {
        it:=idx.iterations[visit]
        part:=fmt.aprintf("iteration %d%s",it.number,"+" if it.summary else "")
        label=part if label=="" else cat(part," / ",label)
        visit=it.loop.parent
    }
    return label
}
// Only an uninterrupted traversal proves that releasing the current element
// covers the contents of the container. Preserve the guards of surrounding
// loops and branches when applying that fact.
loop_full_traversal :: proc(body:^ast.Stmt) -> bool {
    full:=true
    visitor:=ast.Visitor{data=&full,visit=proc(v:^ast.Visitor,node:^ast.Node)->^ast.Visitor {
        if node==nil { return nil }
        #partial switch _ in node.derived {
        case ^ast.Proc_Lit: return nil
        case ^ast.Return_Stmt,^ast.Branch_Stmt,^ast.Or_Return_Expr,^ast.Or_Branch_Expr:
            (cast(^bool)v.data)^=false; return nil
        }
        return v
    }}
    ast.walk(&visitor,body)
    return full
}

// A write may first become reachable in the widened tail. Reserve a loop
// header for that binding even when the prefix happened to leave it alone.
loop_written_slots :: proc(r:^Cleanup_Reader,body,post:^ast.Stmt) -> map[int]bool {
    State :: struct { reader:^Cleanup_Reader, slots:map[int]bool }
    state:=State{r,make(map[int]bool,r.b.scratch)}
    visitor:=ast.Visitor{data=&state,visit=proc(v:^ast.Visitor,node:^ast.Node)->^ast.Visitor {
        if node==nil { return nil }
        state:=cast(^State)v.data
        #partial switch x in node.derived {
        case ^ast.Proc_Lit: return nil
        case ^ast.Assign_Stmt:
            for lhs in x.lhs { if slot:=state.reader.names[name_of(lhs)]; slot!=0 { state.slots[slot]=true } }
        case ^ast.Unary_Expr:
            if x.op.text=="&" { if slot:=state.reader.names[name_of(x.expr)]; slot!=0 { state.slots[slot]=true } }
        }
        return v
    }}
    ast.walk(&visitor,body); if post!=nil { ast.walk(&visitor,post) }
    return state.slots
}

loop_without_trip :: proc(c:^Cleanup_Conditions,p:Cleanup_Predicate,trip:int,memo:^map[Cleanup_Predicate]Cleanup_Predicate) -> Cleanup_Predicate {
    if abs(p)<=1 { return p }
    n:=cleanup_decision_at(c,p)
    if n.variable<trip { return p }
    if n.variable==trip { return n.high }
    if result,ok:=memo^[p]; ok { return result }
    result:=cleanup_decision(c,n.variable,loop_without_trip(c,n.low,trip,memo),loop_without_trip(c,n.high,trip,memo))
    memo^[p]=result; return result
}
loop_element_release :: proc(idx:^Cleanup_Index,site:Cleanup_Site,value:int,scratch:mem.Allocator) -> Cleanup_Predicate {
    visit:=idx.range_values[value]
    if visit==0 || visit!=idx.paths[site.path].iteration { return site.guard }
    guard:=site.guard
    // An extraction identifies an element, not its position in the collection.
    // Folding i == 0 in visit one cannot prove every stored element got freed.
    body_path:=site.path
    for idx.paths[body_path].parent!=0 && idx.paths[idx.paths[body_path].parent].iteration==visit { body_path=idx.paths[body_path].parent }
    if body_path!=site.path || idx.iterations[visit].partial_traversal {
        return cleanup_and(&idx.conditions,guard,GUARD_UNKNOWN)
    }
    memo:=make(map[Cleanup_Predicate]Cleanup_Predicate,scratch)
    for visit!=0 {
        it:=idx.iterations[visit]
        if it.trip==0 { break }
        // Entry tests in this range ask whether there is an element at this
        // position. For a release of that very element, existence is given.
        for path:=site.path;path!=0;path=idx.paths[path].parent {
            branch:=idx.paths[path]; entered:=idx.iterations[branch.iteration]
            if entered.loop!=it.loop || entered.trip!=branch.fork { continue }
            clear(&memo); guard=loop_without_trip(&idx.conditions,guard,entered.trip,&memo)
        }
        visit=it.range_parent
    }
    return guard
}

cleanup_loop :: proc(r:^Cleanup_Reader,stmt,init:^ast.Stmt,test:^ast.Expr,post,body:^ast.Stmt,label:string,n:^ast.Range_Stmt) {
    idx:=r.b.index
    key:=Memory_Loop_Key{location(stmt),idx.paths[r.path].iteration}
    info:=Memory_Loop{entry=r.entry}
    head:=cleanup_child(r); cleanup_statement(&head,init)
    done:=cleanup_child(&head); done.terminated=true
    range:=Loop_Range{count= -1}; container:=Cleanup_Value{}
    if n!=nil {
        range=loop_range(&head,n)
        if range.interval==nil {
            container=cleanup_expr(&head,n.expr); cleanup_backing_access(&head,n.expr,container)
            if container.fixed_length.known { range.count=container.fixed_length.value }
        }
    }
    room:=r.loop_room if r.loop_room>0 else MEMORY_LOOP_NESTED_ROOM
    bound:=min(room,MEMORY_LOOP_EXACT+1)
    if n!=nil && (range.count<0 || range.count>MEMORY_LOOP_EXACT) { bound=min(bound,MEMORY_LOOP_PREFIX+1) }
    initial:=cleanup_child(&head)
    traverses_elements:=n!=nil && range.interval==nil
    exhaustive:=traverses_elements && loop_full_traversal(body)
    uncertain_count:=false
    for ordinal:=1;ordinal<=bound;ordinal+=1 {
        if cleanup_stopping(idx) { return }
        if head.terminated { break }
        path:=cleanup_child(&head)
        condition:=GUARD_TRUE
        if range.interval!=nil {
            hi:=cleanup_expr(&path,range.interval.right)
            current:=loop_integer_binary("+",range.first,{ordinal-1,true}).integer
            condition=loop_bound_test(idx,"<" if range.interval.op.text=="..<" else "<=",current,hi)
        } else if n!=nil {
            if range.count<0 { condition=GUARD_UNKNOWN }
            else if ordinal>range.count { condition=GUARD_FALSE }
        } else if test!=nil { condition=cleanup_expr(&path,test).predicate }
        if condition==GUARD_FALSE {
            memory_append_unique(&info.exits,ordinal-1); cleanup_loop_exit(&done,&path); break
        }
        fork:=cleanup_id(idx)
        if condition==GUARD_UNKNOWN { uncertain_count=true; condition=cleanup_decision(&idx.conditions,fork,GUARD_FALSE,GUARD_TRUE) }
        if uncertain_count { bound=min(bound,max(ordinal,MEMORY_LOOP_PREFIX+1)) }
        run:=cleanup_and(&idx.conditions,path.guard,condition)
        skip:=cleanup_and(&idx.conditions,path.guard,-condition)
        if skip!=GUARD_FALSE {
            exit:=cleanup_child(&path); exit.guard=skip; exit.path=cleanup_path(&path,fork,2)
            memory_append_unique(&info.exits,ordinal-1); cleanup_loop_exit(&done,&exit)
        }
        if run==GUARD_FALSE { break }
        summary:=ordinal==bound && !(n!=nil && range.count==ordinal)
        path.path=cleanup_path(&head,fork,1)
        visit:=len(idx.iterations)
        append(&idx.iterations,Memory_Iteration{
            loop=key,number=ordinal,summary=summary,optional=run!=GUARD_TRUE,
            partial_traversal=traverses_elements && !exhaustive,range_parent=container.range_visit,
            trip=fork if exhaustive && range.count<0 else 0,first_value=idx.next+1,back_guard=GUARD_FALSE,
        })
        idx.paths[path.path].iteration=visit; append(&info.visits,visit)
        head.path=path.path
        path.guard=run; path.loop_room=max(1,room/bound)
        header:=make(map[int]int,r.b.scratch)
        if summary {
            info.summarized=true
            written:=loop_written_slots(&path,body,post)
            for slot in cleanup_ordered_slots(path.values,r.b.scratch) {
                b:=&path.values[slot]
                previous:=initial.values[slot].value
                if written[slot] || previous.integer!=b.value.integer || previous.integer_choice!=b.value.integer_choice {
                    b.value.integer={}; b.value.integer_choice={}
                }
                if written[slot] || previous.predicate!=b.value.predicate { b.value.predicate=GUARD_UNKNOWN }
                if b.value.id==0 || b.persistent || b.value.id==previous.id && !written[slot] { continue }
                phi:=cleanup_id(idx); cleanup_link(idx,b.value.id,phi)
                idx.loop_headers[phi]={b.value.id,0}
                header[slot]=phi
                b.value.id=phi; b.value.binding=0
                b.value.integer={}; b.value.integer_choice={}; b.value.predicate=GUARD_UNKNOWN
            }
        }
        if n!=nil { loop_range_bind(&path,n,range,container,ordinal,summary) }
        control:=Cleanup_Control{parent=r.control,path=path.path,label=label,loop=true}; path.control=&control
        cleanup_statement(&path,body)
        if control.breaks!=nil { memory_append_unique(&info.exits,ordinal); cleanup_loop_exit(&done,control.breaks) }
        if path.terminated { idx.exits[path.path]=path.exit }
        cleanup_resume(&path,control.continues)
        if path.terminated { break }
        cleanup_statement(&path,post)
        if path.terminated { break }
        if summary {
            idx.iterations[visit].back_guard=path.guard
            for slot in cleanup_ordered_slots(header,r.b.scratch) {
                phi:=header[slot]
                back:=path.values[slot].value.id; idx.loop_headers[phi]={idx.loop_headers[phi][0],back}; cleanup_link(idx,back,phi)
            }
            // A conditionless loop only exits through an actual break. For a
            // range or changing condition, the tail may eventually finish.
            exit_guard:=path.guard
            if test!=nil && n==nil {
                if name:=name_of(test); name=="true" { exit_guard=GUARD_FALSE }
                else if slot,known:=path.names[name]; known {
                    exit_guard=cleanup_and(&idx.conditions,path.guard,-path.values[slot].value.predicate)
                }
            }
            if (n!=nil || test!=nil) && exit_guard!=GUARD_FALSE {
                path.guard=exit_guard
                memory_append_unique(&info.exits,ordinal); cleanup_loop_exit(&done,&path)
            }
            break
        }
        cleanup_child_done(&head,&path)
        if n!=nil && ordinal==range.count {
            memory_append_unique(&info.exits,ordinal); cleanup_loop_exit(&done,&head); break
        }
    }
    idx.loops[key]=info
    cleanup_child_done(r,&done)
}

Loop_Replacement :: struct { before,after:int, site:Cleanup_Site }

// A new assignment can prove where a local loses its last reference. Limit
// this inference to plain local versions: an escaped/contained alias needs
// its own ownership analysis, and a release before replacement is valid.
loop_drop_sites :: proc(idx:^Cleanup_Index) -> map[int]int {
    result:=make(map[int]int)
    allocs:=make(map[int]int)
    for a,i in idx.allocations { allocs[a.value]=i }
    escaped:=make(map[int]bool)
    for read in idx.reads { if read.unknown { escaped[read.value]=true } }
    released:=make(map[int][dynamic]Cleanup_Site)
    for r in idx.releases { list:=released[r.value]; append(&list,r.site); released[r.value]=list }
    for rep,i in idx.loop_replacements {
        next,ok:=allocs[rep.after]; if !ok { continue }
        it:=idx.iterations[idx.paths[rep.site.path].iteration]
        header,phi:=idx.loop_headers[rep.before]
        before:=header[0] if phi else rep.before
        prev,found:=allocs[before]
        if !found || idx.allocations[prev].site.source!=idx.allocations[next].site.source { continue }
        safe:=!escaped[before] && !escaped[rep.before]
        for value in ([2]int{before,rep.before}) {
            edges:=cleanup_edges(idx.forward,value)
            for arc in edges.arcs { edge:=cleanup_bound(edges,arc); if edge.to not_in idx.loop_headers && (edge.to not_in idx.loop_choices || edge.to in idx.selections) { safe=false; break } }
            uses:=released[value]
            for release in uses {
                if release.entry==rep.site.entry && cleanup_compatible(idx,rep.site.path,release.path) { safe=false; break }
            }
        }
        if !safe { continue }
        result[prev]=i+1
        if phi && it.summary && header[1]==rep.after {
            escape:=escaped[rep.after]
            edges:=cleanup_edges(idx.forward,rep.after)
            for arc in edges.arcs { edge:=cleanup_bound(edges,arc); if edge.to not_in idx.loop_headers && (edge.to not_in idx.loop_choices || edge.to in idx.selections) { escape=true } }
            // A release of the freshly assigned value inside the loop balances
            // each visit. A post-loop release only balances the last visit.
            releases:=released[rep.after]
            for release in releases {
                if idx.paths[release.path].iteration==idx.paths[rep.site.path].iteration { escape=true }
            }
            if !escape { result[next]=i+1 }
        }
    }
    return result
}

// The tail has a back edge as well as a lexical ordering. Only a value
// surviving that edge can be stale at a subsequent visit. A fresh allocation
// in the body gets a different identity on the next execution.
loop_prior_release :: proc(idx:^Cleanup_Index,release:Cleanup_Release,site:Cleanup_Site,value:int) -> bool {
    visit:=idx.paths[site.path].iteration
    if visit==0 || idx.paths[release.site.path].iteration!=visit { return false }
    it:=idx.iterations[visit]
    if !it.summary || it.back_guard==GUARD_FALSE { return false }
    carried:=release.value==value && value<it.first_value
    if header,ok:=idx.loop_headers[value]; ok && header[1]==release.value { carried=true }
    return carried && cleanup_and(&idx.conditions,it.back_guard,release.site.guard)!=GUARD_FALSE
}
