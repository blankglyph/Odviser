package engine

import "core:fmt"
import "core:strings"
import "core:path/filepath"
import ast "core:odin/ast"

// Step indices are in execution order along one selected source path. Track
// zero is reserved for expressions whose backing storage is unknown.
Memory_Track :: struct {
    name, origin, arena: string,
    first, last, uncertain: int,
    incoming, local: bool,
    instance:^Memory_Lane_Instance,
    family:[]int,
}
Memory_Reference :: struct { name:string, track, first, until:int, storage_name:bool }
Memory_Source_Reference :: struct { source:Source_Location, step,track:int }
Memory_Step :: struct {
    label, excerpt:string,
    reset_arena:string,
    source:Source_Location,
    source_span:Source_Location, // Narrow navigation range for a compound statement.
    node:Id,
    track:int,
    uses,hazards,prior_hazards:[dynamic]int,
    effects:bit_set[Memory_Release_Effect],
    branch, take_then, unknown:bool,
    branch_offset,iteration:int,
    iteration_title:string,
    arms:[]string, arm:int,
    results:[]int,
}
Memory_Node_Visit :: struct { node:Id, iteration:int }
Memory_Trace :: struct {
    tracks:[dynamic]Memory_Track,
    refs:[dynamic]Memory_Reference,
    source_refs:[dynamic]Memory_Source_Reference,
    steps:[dynamic]Memory_Step,
    by_node:map[Id]int,
    by_visit,read_visit:map[Memory_Node_Visit]int,
    generated:bool,
    has_branch:bool,
    message:string,
}
Memory_Value :: struct { track:int, zero:bool, results:[]int }
Memory_Slot :: struct {
    name:string,
    root, depth, first, reference, cell, cell_reference, value_since:int,
    value:Memory_Value,
    active, indirect:bool,
}
Memory_Lane_Defer :: struct { stmt:^ast.Defer_Stmt, guard:^ast.Call_Expr }
Memory_Reader :: struct {
    deferred:[dynamic]Memory_Lane_Defer,
    trace:^Memory_Trace,
    file:^ast.File,
    choices:map[int]bool,
    lanes:Memory_Lane_Model,
    arms:map[int]int,
    when_scope:Body_Projection,
    jump,jump_label:string,
    slots:[dynamic]Memory_Slot,
    nodes:map[[2]int]Id,
    lines:map[int]Id,
    pending_reads:[dynamic]Id,
    pending_uses,pending_hazards,pending_prior:[dynamic]int,
    focus:^Memory_Evidence,
    depth,iteration:int,
    returning, stopped, source_only:bool,
    defer_node:Id,
    exit_node:Id,
    results:[]Parameter,
}

memory_key :: proc(r:^Memory_Reader,expr:^ast.Expr) -> string {
    if expr==nil { return "" }
    #partial switch x in expr.derived {
    case ^ast.Ident: return x.name
    case ^ast.Paren_Expr: return memory_key(r,x.expr)
    case ^ast.Deref_Expr:
        base:=memory_key(r,x.expr)
        if base!="" { return cat(base,"^") }
    case ^ast.Selector_Expr:
        base:=memory_key(r,x.expr)
        if base!="" { return cat(base,".",x.field.name) }
    }
    return ""
}
memory_local :: proc(r:^Memory_Reader,name:string) -> int {
    for i:=len(r.slots)-1;i>=1;i-=1 {
        if r.slots[i].active && r.slots[i].name==name && r.slots[i].root==0 { return i }
    }
    return 0
}
memory_slot :: proc(r:^Memory_Reader,name:string,declare:=false) -> int {
    if name=="" || name=="_" { return 0 }
    depth,root:=r.depth,0
    if dot:=strings.index(name,"."); dot>=0 {
        root=memory_local(r,name[:dot])
        depth=0
        if root>0 && !r.slots[root].indirect { depth=r.slots[root].depth }
        if name=="context.allocator" {
            for i:=len(r.slots)-1;i>=1;i-=1 { if r.slots[i].active && r.slots[i].name==name { return i } }
        }
    } else if !declare {
        if id:=memory_local(r,name); id!=0 { return id }
        depth=0
    }
    if !declare {
        for i:=len(r.slots)-1;i>=1;i-=1 { if r.slots[i].active && r.slots[i].root==root && r.slots[i].name==name { return i } }
    }
    first:=0 if depth==0 else len(r.trace.steps)-1
    append(&r.slots,Memory_Slot{name=name,root=root,depth=depth,first=first,reference= -1,active=true})
    return len(r.slots)-1
}
memory_step :: proc(r:^Memory_Reader,n:^ast.Node,label:string) -> ^Memory_Step {
    loc:=location(n)
    id:=r.nodes[{loc.offset,loc.end_offset}]
    if r.trace.generated { id=r.lines[loc.line] }
    if id==0 { id=r.defer_node }
    append(&r.trace.steps,Memory_Step{label=label,iteration=r.iteration,iteration_title=memory_visit_title(r.lanes.lookup.index,r.iteration),source=loc,node=id,excerpt=source_slice(r.file,n)})
    i:=len(r.trace.steps)-1
    for read in r.pending_reads { r.trace.by_node[read]=i; r.trace.by_visit[{read,r.iteration}]=i }
    clear(&r.pending_reads)
    for id in r.pending_hazards { memory_append_unique(&r.trace.steps[i].hazards,id) }; clear(&r.pending_hazards)
    for id in r.pending_prior { memory_append_unique(&r.trace.steps[i].prior_hazards,id) }; clear(&r.pending_prior)
    for id in r.pending_uses { memory_append_unique(&r.trace.steps[i].uses,id) }; clear(&r.pending_uses)
    if id!=0 && label!="Iteration" && label!="End scope" && label!="Exit" && label!="Entry" { r.trace.by_node[id]=i; r.trace.by_visit[{id,r.iteration}]=i }
    return &r.trace.steps[i]
}
memory_source_reference :: proc(r:^Memory_Reader,expr:^ast.Expr,step,track:int) {
    if r.source_only && track>0 { append(&r.trace.source_refs,Memory_Source_Reference{location(expr),step,track}) }
}
memory_track :: proc(r:^Memory_Reader,name,origin,arena:string,first:int) -> int {
    append(&r.trace.tracks,Memory_Track{name=name,origin=origin,arena=arena,first=first,last= -1,uncertain= -1})
    return len(r.trace.tracks)-1
}
memory_bind :: proc(r:^Memory_Reader,id:int,value:Memory_Value,at:int) {
    if id<=0 { return }
    slot:=&r.slots[id]
    if slot.reference>=0 { r.trace.refs[slot.reference].until=at; slot.reference= -1 }
    slot.value=value
    slot.value_since=at
    if value.track>0 {
        slot.reference=len(r.trace.refs)
        append(&r.trace.refs,Memory_Reference{slot.name,value.track,at,-1,false})
    }
}
memory_cell :: proc(r:^Memory_Reader,id:int) -> int {
    slot:=&r.slots[id]
    if slot.cell==0 {
        slot.cell=memory_track(r,slot.name,slot.depth>0 ? "Local storage" : "Addressable storage","",max(0,slot.first))
        r.trace.tracks[slot.cell].local=slot.depth>0
        slot.cell_reference=len(r.trace.refs)
        append(&r.trace.refs,Memory_Reference{slot.name,slot.cell,max(0,slot.first),-1,true})
    }
    return slot.cell
}
memory_argument :: proc(arg:^ast.Expr) -> ^ast.Expr {
    if named,ok:=arg.derived.(^ast.Field_Value); ok { return named.value }
    return arg
}
memory_unknown :: proc(r:^Memory_Reader,track:int) {
    if track>0 && !r.trace.tracks[track].local && r.trace.tracks[track].uncertain<0 { r.trace.tracks[track].uncertain=len(r.trace.steps)-1 }
}
memory_call_effect_unknown :: proc(r:^Memory_Reader,value:Memory_Value) {
    if value.track==0 { return }
    memory_unknown(r,value.track)
    for &slot,id in r.slots {
        if id==0 || !slot.active { continue }
        // A call receiving &local can replace local. A call receiving a
        // pointer to a record can replace its fields through any known alias.
        if slot.cell==value.track || slot.root>0 && r.slots[slot.root].value.track==value.track {
            memory_unknown(r,slot.value.track)
            memory_bind(r,id,{},len(r.trace.steps)-1)
        }
    }
}
memory_expr :: proc(r:^Memory_Reader,expr:^ast.Expr,hint:string) -> Memory_Value {
    if expr==nil { return {} }
    #partial switch x in expr.derived {
    case ^ast.Ident:
        if name_of(expr)=="nil" { return {zero=true} }
        return memory_read(r,expr)
    case ^ast.Selector_Expr:
        key:=memory_key(r,expr)
        if key=="" { _=memory_expr(r,x.expr,"") }
        else { return memory_read(r,expr) }
    case ^ast.Paren_Expr: return memory_expr(r,x.expr,hint)
    case ^ast.Slice_Expr: return memory_expr(r,x.expr,hint)
    case ^ast.Unary_Expr:
        if x.op.text=="&" {
            if id:=memory_slot(r,memory_key(r,x.expr)); id>0 {
                track:=memory_cell(r,id)
                memory_source_reference(r,x.expr,len(r.trace.steps),track)
                return {track=track}
            }
        } else { _=memory_expr(r,x.expr,"") }
    case ^ast.Call_Expr:
        values:=make([]Memory_Value,len(x.args))
        for arg,i in x.args { values[i]=memory_expr(r,memory_argument(arg),"") }
        step:=memory_step(r,expr,source_slice(r.file,x.expr))
        for v in values { if v.track>0 { append(&step.uses,v.track) } }
        return memory_lane_call(r,step,x,values,hint)
    case ^ast.Deref_Expr:
        address:=memory_expr(r,x.expr,"")
        for slot,i in r.slots { if i>0 && slot.active && slot.cell!=0 && slot.cell==address.track { return slot.value } }
        return memory_read(r,expr)
    case ^ast.Comp_Lit:
        for elem in x.elems { _=memory_expr(r,memory_argument(elem),"") }
        if items:=r.lanes.starts[{location(expr),r.iteration}]; len(items)>0 {
            step:=memory_step(r,expr,"Allocate")
            return memory_lane_start(r,step,items[:],hint)
        }
    case ^ast.Binary_Expr:
        _=memory_expr(r,x.left,"")
        if x.op.text=="&&" || x.op.text=="||" || x.op.text=="or_else" {
            // The right operand can be skipped. Never report an unconditional release there.
            s:=memory_step(r,x.right,"Conditional operand"); s.unknown=true
            for _,i in r.trace.tracks { memory_unknown(r,i) }
        } else { _=memory_expr(r,x.right,"") }
    case ^ast.Index_Expr:
        _=memory_expr(r,x.expr,""); _=memory_expr(r,x.index,"")
        items:=r.lanes.elements[{location(expr),r.iteration}]
        return memory_element_track(items[:])
    }
    return {}
}
memory_element_track :: proc(items:[]^Memory_Lane_Instance) -> Memory_Value {
    track:=0
    for item in items {
        if item.track==0 { continue }
        if track!=0 && track!=item.track { return {} }
        track=item.track
    }
    return {track=track}
}
memory_read :: proc(r:^Memory_Reader,expr:^ast.Expr) -> Memory_Value {
    id:=memory_slot(r,memory_key(r,expr)); if id==0 { return {} }
    slot:=r.slots[id]; track:=slot.value.track; if track==0 { track=slot.cell }
    node:=r.nodes[{expr.pos.offset,expr.end.offset}]
    if track!=0 {
        memory_append_unique(&r.pending_uses,track)
        if r.lanes.prior_hazards[{location(expr),r.iteration}] {
            memory_append_unique(&r.pending_hazards,track); memory_append_unique(&r.pending_prior,track)
        }
        earlier:=r.lanes.hazards[{location(expr),r.iteration}]
        for release in earlier {
            members:=r.trace.tracks[track].family
            if len(members)==0 { members=[]int{track} }
            for id in members {
                t:=r.trace.tracks[id]
                if t.last>=0 && r.trace.steps[t.last].source==release.source && r.trace.steps[t.last].iteration==release.parent ||
                   t.uncertain>=0 && r.trace.steps[t.uncertain].source==release.source && r.trace.steps[t.uncertain].iteration==release.parent {
                    memory_append_unique(&r.pending_hazards,id)
                }
            }
        }
    }
    if node!=0 && track!=0 {
        r.trace.read_visit[{node,r.iteration}]=track; append(&r.pending_reads,node)
    }
    memory_source_reference(r,expr,len(r.trace.steps),track)
    return slot.value
}

memory_release_scope :: proc(r:^Memory_Reader,at:int) {
    for &s,i in r.slots {
        if i==0 || !s.active || s.depth!=r.depth { continue }
        memory_bind(r,i,{},at); s.active=false
        if s.cell>0 {
            if r.trace.tracks[s.cell].last<0 { r.trace.tracks[s.cell].last=at }
            r.trace.refs[s.cell_reference].until=at
        }
    }
}
memory_block :: proc(r:^Memory_Reader,stmt:^ast.Stmt,procedure:=false) {
    if stmt==nil { return }
    r.depth+=1
    mark:=len(r.deferred)
    stmts:=[]^ast.Stmt{stmt}
    block,is_block:=stmt.derived.(^ast.Block_Stmt)
    if is_block { stmts=block.stmts }
    if arm,ok:=stmt.derived.(^ast.Case_Clause); ok { stmts=arm.body }
    for child in stmts {
        if d,ok:=child.derived.(^ast.Defer_Stmt); ok {
            step:=memory_step(r,child,"Schedule defer")
            if d.stmt!=nil { step.source_span=step.source; step.source_span.end_offset=d.stmt.pos.offset }
            append(&r.deferred,Memory_Lane_Defer{stmt=d})
        } else { memory_statement(r,child) }
        if r.returning || r.stopped || r.jump!="" { break }
    }
    if !r.stopped {
        for len(r.deferred)>mark {
            action:=pop(&r.deferred)
            if action.guard!=nil {
                s:=memory_step(r,action.guard,"Guard end"); memory_lane_events(r,s,true); continue
            }
            old:=r.defer_node; d:=action.stmt; loc:=location(d)
            r.defer_node=r.nodes[{loc.offset,loc.end_offset}]
            returning,jump,label:=r.returning,r.jump,r.jump_label; r.returning=false; r.jump=""
            memory_statement(r,d.stmt); r.returning=returning; r.jump=jump; r.jump_label=label; r.defer_node=old
            if r.stopped { break }
        }
    }
    if !r.stopped {
        last:=memory_step(r,stmt,procedure ? "Exit" : "End scope"); last.excerpt="}"
        if is_block { last.source.line=block.close.line; last.source.column=block.close.column; last.source.offset=block.close.offset; last.source.end_offset=last.source.offset+1 }
        else { last.source_span=last.source; last.source_span.offset=last.source_span.end_offset-1 }
        last.node=0
        if procedure && r.returning { last.node=r.exit_node }
        if procedure && !r.returning {
            for result in r.results { if id:=memory_local(r,result.name); id>0 && r.slots[id].value.track>0 {
                append(&r.trace.refs,Memory_Reference{cat("Return ",result.name),r.slots[id].value.track,len(r.trace.steps)-1,-1,false})
            } }
        }
        memory_release_scope(r,len(r.trace.steps)-1)
    }
    r.depth-=1
}
memory_focus_visit :: proc(r:^Memory_Reader,site:Cleanup_Site) -> bool {
    if r.iteration==0 { return true }
    idx:=r.lanes.lookup.index
    for visit:=idx.paths[site.path].iteration;visit!=0;visit=idx.iterations[visit].loop.parent {
        if visit==r.iteration { return true }
    }
    return false
}
memory_focus_inside :: proc(r:^Memory_Reader,n:^ast.Stmt) -> bool {
    if n==nil || r.focus==nil { return false }
    for s in r.focus.steps {
        if s.site.entry==r.lanes.entry && memory_focus_visit(r,s.site) && s.site.source.offset>=n.pos.offset && s.site.source.end_offset<=n.end.offset { return true }
    }
    return false
}
// A selected witness beyond an early return must take a continuing arm.
memory_focus_after :: proc(r:^Memory_Reader,stmt:^ast.Stmt) -> bool {
    if r.focus==nil { return false }
    for s in r.focus.steps {
        if s.site.entry==r.lanes.entry && s.site.source.offset>=stmt.end.offset { return true }
    }
    return false
}
memory_choice_offset :: proc(r:^Memory_Reader,stmt:^ast.Stmt) -> int {
    if r.iteration==0 { return stmt.pos.offset }
    return -(r.iteration*(len(r.file.src)+1)+stmt.pos.offset+1)
}
memory_loop :: proc(r:^Memory_Reader,stmt,init:^ast.Stmt,cond:^ast.Expr,post,body:^ast.Stmt,label:string,is_range:bool) {
    outer:=r.iteration; r.depth+=1
    defer { r.iteration=outer; memory_release_scope(r,len(r.trace.steps)-1); r.depth-=1 }
    memory_statement(r,init)
    header:=cond
    if is_range {
        if interval:=loop_interval(cond); interval!=nil { _=memory_expr(r,interval.left,""); header=interval.right }
        else { _=memory_expr(r,cond,""); header=nil }
    }
    idx:=r.lanes.lookup.index
    key:=Memory_Loop_Key{location(stmt),outer}
    plan,ok:=idx.loops[key]
    s:=memory_step(r,stmt,"Loop"); s.excerpt=source_slice(r.file,cond)
    header_span:=s.source
    if body!=nil { header_span.end_offset=body.pos.offset+1 }
    s.source_span=header_span
    if !ok { s.unknown=true; r.stopped=true; r.trace.message="No feasible indexed loop path for this selection."; return }
    // Exit counts include zero and exits through break. A loop that always
    // returns or continues forever still has observable body steps.
    counts:=plan.exits
    max_count:=len(plan.visits)
    if len(counts)==0 || counts[len(counts)-1]!=max_count { counts=make([dynamic]int); append(&counts,..plan.exits[:]); memory_append_unique(&counts,max_count) }
    s.arms=make([]string,len(counts))
    selected:=0
    wanted:=max_count if len(counts)==1 else min(1,max_count)
    if r.focus!=nil {
        for step in r.focus.steps {
            for it:=idx.paths[step.site.path].iteration;it!=0;it=idx.iterations[it].loop.parent {
                if idx.iterations[it].loop==key { wanted=max(wanted,idx.iterations[it].number) }
            }
        }
    }
    selected=len(counts)-1
    for count,i in counts { if count>=wanted { selected=i; break } }
    for count,i in counts {
        title:=fmt.aprintf("%d iterations",count)
        if count==0 { title="Skip loop" } else if count==1 { title="One iteration" }
        if plan.summarized && count==max_count { title=fmt.aprintf("%d or more iterations",count) }
        s.arms[i]=title
    }
    s.branch_offset=memory_choice_offset(r,stmt)
    if choice,found:=r.arms[s.branch_offset]; found { selected=clamp(choice,0,len(counts)-1) }
    s.arm=selected; s.branch=len(counts)>1
    count:=counts[selected]
    if plan.summarized { r.trace.message="Later iterations share a summary. Exact counts and loop-carried values can be uncertain." }
    if idx.widened_loops[key] { r.trace.message="Complex loop conditions were summarized. Branch correlations can be uncertain." }
    for visit,i in plan.visits {
        if i>=count { break }
        _=memory_expr(r,header,"")
        r.iteration=visit
        memory_step(r,stmt,"Iteration").source_span=header_span
        if n,ok:=stmt.derived.(^ast.Range_Stmt); ok {
            for expr in n.vals {
                value:=expr
                if ref,ok:=expr.derived.(^ast.Unary_Expr); ok { value=ref.expr }
                name:=name_of(value)
                if name=="" || name=="_" { continue }
                items:=r.lanes.elements[{location(expr),visit}]
                memory_bind(r,memory_slot(r,name,true),memory_element_track(items[:]),len(r.trace.steps)-1)
            }
        }
        memory_statement(r,body)
        if (r.jump=="break" || r.jump=="continue") && (r.jump_label=="" || r.jump_label==label) {
            stop:=r.jump=="break"; r.jump=""; r.jump_label=""
            if stop { return }
        }
        if r.returning || r.jump!="" || r.stopped { return }
        memory_statement(r,post)
    }
    _=memory_expr(r,header,"")
    r.iteration=outer
    possible_exit:=false
    for exit in plan.exits { if exit==count { possible_exit=true } }
    if !possible_exit {
        r.stopped=true; r.trace.message="This path has no established loop exit."
    }
}
memory_switch :: proc(r:^Memory_Reader,stmt,init:^ast.Stmt,cond:^ast.Expr,body:^ast.Stmt,label:string) {
    r.depth+=1
    defer { memory_release_scope(r,len(r.trace.steps)-1); r.depth-=1 }
    memory_statement(r,init); _=memory_expr(r,cond,"")
    step:=memory_step(r,stmt,"Switch")
    if body!=nil { step.source_span=step.source; step.source_span.end_offset=body.pos.offset+1 }
    block,ok:=body.derived.(^ast.Block_Stmt); if !ok { return }
    titles:[dynamic]string; cases:[dynamic]^ast.Stmt
    has_default:=false
    for child in block.stmts {
        clause,valid:=child.derived.(^ast.Case_Clause); if !valid { continue }
        title:="Default"
        if len(clause.list)>0 {
            title=strings.trim_space(r.file.src[clause.case_pos.offset+4:clause.terminator.pos.offset])
        } else { has_default=true }
        append(&titles,title); append(&cases,child)
    }
    if !has_default { append(&titles,"No match") }
    step.branch=true; step.branch_offset=memory_choice_offset(r,stmt)
    step.arms=titles[:]; selected,chosen:=r.arms[step.branch_offset]
    if !chosen {
        if memory_focus_after(r,stmt) {
            for selected<len(cases) && r.lanes.lookup.index.returning_arms[location(cases[selected])] { selected+=1 }
        }
        for clause,i in cases { if memory_focus_inside(r,clause) { selected=i; break } }
    }
    step.arm=clamp(selected,0,len(titles)-1)
    for i:=step.arm;i<len(cases);i+=1 {
        memory_block(r,cases[i])
        if r.jump=="fallthrough" { r.jump=""; continue }
        if r.jump=="break" && (r.jump_label=="" || r.jump_label==label) { r.jump=""; r.jump_label="" }
        break
    }
}
memory_store :: proc(r:^Memory_Reader,stmt:^ast.Stmt,names,values:[]^ast.Expr,declare:bool,typ:string="") {
    // Evaluate the complete right side before overwriting any reference.
    rhs:=make([]Memory_Value,len(names))
    for expr,i in values {
        hint:=""; if i<len(names) { hint=memory_key(r,names[i]) }
        v:=memory_expr(r,expr,hint); if i<len(rhs) { rhs[i]=v }
        if len(values)==1 {
            for id,j in v.results {
                if j>=len(rhs) { break }
                rhs[j].track=id
                if j>0 && id>0 {
                    for member in r.trace.tracks[id].family { r.trace.tracks[member].name=memory_key(r,names[j]) }
                }
            }
        }
    }
    for lhs in names {
        if deref,ok:=lhs.derived.(^ast.Deref_Expr); ok { _=memory_expr(r,deref.expr,"") }
        else if memory_key(r,lhs)=="" { _=memory_expr(r,lhs,"") }
    }
    step:=memory_step(r,stmt,declare ? "Declare" : "Store")
    if items:=r.lanes.starts[{step.source,r.iteration}]; len(items)>0 {
        v:=memory_lane_start(r,step,items[:],items[0].origin.label)
        memory_bind(r,memory_slot(r,items[0].origin.label),v,len(r.trace.steps)-1)
    }
    for lhs,i in names {
        key:=memory_key(r,lhs); id:=memory_slot(r,key,declare)
        if id<=0 { if key=="" { step.unknown=true }; continue }
        if !declare {
            for &field,j in r.slots { if j>0 && field.active && field.root==id {
                memory_bind(r,j,{},len(r.trace.steps)-1); field.active=false
            } }
        }
        if declare && len(values)==0 { rhs[i].zero=true }
        memory_bind(r,id,rhs[i],len(r.trace.steps)-1)
        scalar:=numeric_type(typ) || typ=="bool" || typ=="byte" || typ=="rune"
        if declare && typ=="" && i<len(values) {
            inferred:=body_literal_type_from_expr(values[i]); scalar=numeric_type(inferred) || inferred=="bool" || inferred=="rune"
        }
        if declare && rhs[i].track==0 && scalar {
            step.track=memory_cell(r,id)
        }
        if rhs[i].track!=0 { step.track=rhs[i].track; step.label=cat("Store ",key) }
        track:=rhs[i].track
        if track==0 { track=r.slots[id].cell }
        memory_source_reference(r,lhs,len(r.trace.steps)-1,track)
    }
}
body_literal_type_from_expr :: proc(expr:^ast.Expr) -> string {
    if literal,ok:=expr.derived.(^ast.Basic_Lit); ok { return body_literal_type(literal.tok.text,"?") }
    if name:=name_of(expr); name=="true" || name=="false" { return "bool" }
    return ""
}
memory_statement :: proc(r:^Memory_Reader,stmt:^ast.Stmt) {
    if stmt==nil { return }
    #partial switch x in stmt.derived {
    case ^ast.Empty_Stmt:
    case ^ast.Block_Stmt: memory_block(r,stmt)
    case ^ast.Value_Decl: memory_store(r,stmt,x.names,x.values,true,source_slice(r.file,x.type))
    case ^ast.Assign_Stmt:
        if r.trace.generated && len(x.lhs)==1 && name_of(x.lhs[0])=="_" && len(x.rhs)==1 && name_of(x.rhs[0])!="" { return }
        if x.op.text=="=" { memory_store(r,stmt,x.lhs,x.rhs,false) }
        else {
            for lhs in x.lhs { _=memory_expr(r,lhs,"") }
            for rhs in x.rhs { _=memory_expr(r,rhs,"") }
            memory_step(r,stmt,"Update")
        }
    case ^ast.Expr_Stmt:
        before:=len(r.trace.steps); _=memory_expr(r,x.expr,"")
        if before==len(r.trace.steps) { memory_step(r,stmt,"Evaluate") }
    case ^ast.If_Stmt:
        r.depth+=1
        memory_statement(r,x.init); _=memory_expr(r,x.cond,"")
        s:=memory_step(r,stmt,"Branch"); s.excerpt=source_slice(r.file,x.cond); s.source=location(x.cond); s.branch=true; s.branch_offset=memory_choice_offset(r,stmt)
        chosen,exists:=r.choices[s.branch_offset]
        s.take_then=chosen if exists else !memory_focus_inside(r,x.else_stmt)
        if !exists && memory_focus_after(r,stmt) && r.lanes.lookup.index.returning_arms[location(x.body)] && !memory_focus_inside(r,x.body) {
            s.take_then=false
        }
        switch r.lanes.lookup.index.iteration_conditions[{location(stmt),r.iteration}] {
        case .Yes: s.take_then=true; s.branch=false
        case .No: s.take_then=false; s.branch=false
        case .Unknown:
        }
        if s.take_then { memory_statement(r,x.body) } else { memory_statement(r,x.else_stmt) }
        if !r.stopped { memory_release_scope(r,len(r.trace.steps)-1) }
        r.depth-=1
    case ^ast.For_Stmt:
        memory_loop(r,stmt,x.init,x.cond,x.post,x.body,name_of(x.label),false)
    case ^ast.Range_Stmt:
        memory_loop(r,stmt,x.init,x.expr,nil,x.body,name_of(x.label),true)
    case ^ast.Switch_Stmt:
        memory_switch(r,stmt,x.init,x.cond,x.body,name_of(x.label))
    case ^ast.Type_Switch_Stmt:
        memory_switch(r,stmt,x.tag,nil,x.body,name_of(x.label))
    case ^ast.When_Stmt:
        choice:=body_when_choice(&r.when_scope,x.cond)
        if choice==.Unknown {
            s:=memory_step(r,stmt,"Conditional compilation"); s.branch=true; s.branch_offset=memory_choice_offset(r,stmt)
            if x.body!=nil { s.source_span=s.source; s.source_span.end_offset=x.body.pos.offset+1 }
            selected,ok:=r.choices[s.branch_offset]; s.take_then=!ok || selected
            memory_statement(r,x.body if s.take_then else x.else_stmt)
        } else { memory_statement(r,x.body if choice==.Yes else x.else_stmt) }
    case ^ast.Branch_Stmt:
        memory_step(r,stmt,x.tok.text); r.jump=x.tok.text; r.jump_label=name_of(x.label)
    case ^ast.Return_Stmt:
        values:[dynamic]Memory_Value
        for arg in x.results { append(&values,memory_expr(r,arg,"")) }
        if len(x.results)==0 {
            for result in r.results {
                id:=memory_local(r,result.name); append(&values,r.slots[id].value)
            }
        }
        s:=memory_step(r,stmt,"Return"); r.exit_node=s.node
        for v,i in values { if v.track>0 { s.track=v.track; append(&r.trace.refs,Memory_Reference{fmt.aprintf("Return value %d",i+1),v.track,len(r.trace.steps)-1,-1,false}) } }
        r.returning=true
    case:
        s:=memory_step(r,stmt,"Unknown path"); s.unknown=true
        r.stopped=true; r.trace.message="Trace ends at control flow or a statement whose effects are unknown."
    }
}

memory_trace :: proc(g:^Graph,entry:^Catalog_Entry,choices:map[int]bool,catalog:^Catalog=nil,mappings:[]Source_Map=nil,lookup:^Memory_Evidence_Index=nil,focus:^Memory_Evidence=nil,arms:map[int]int=nil) -> Memory_Trace {
    t:=Memory_Trace{by_node=make(map[Id]int),generated=mappings!=nil}
    if entry==nil || entry.body==nil || entry.file==nil { t.message="No indexed procedure body is available."; return t }
    catalog,entry,lookup:=catalog,entry,lookup
    local:Memory_Evidence_Index
    if lookup==nil || catalog==nil {
        catalog,entry=memory_lane_catalog_entry(catalog,entry)
        if entry==nil { t.message="No indexed procedure body is available."; return t }
        idx:=new(Cleanup_Index); idx^=build_cleanup_index(catalog,true)
        overview:=new(Memory_Overview); overview^=memory_overview(idx,catalog)
        local=memory_evidence_index(idx,overview); lookup=&local
    }
    ei:= -1
    for x,i in catalog.entries { if x.body==entry.body && x.file==entry.file && x.name==entry.name { ei=i; break } }
    if ei<0 { t.message="Procedure is absent from this memory index."; return t }
    r:=Memory_Reader{trace=&t,file=entry.file,choices=choices,arms=arms,focus=focus,when_scope={catalog=catalog,entry=entry,frame= -1},nodes=make(map[[2]int]Id),lines=make(map[int]Id),results=entry.results[:],source_only=g==nil}
    if g!=nil {
        for &n in g.nodes { if n.source.file!="" { r.nodes[{n.source.offset,n.source.end_offset}]=n.id } }
        for m in mappings { if m.graph==g.id { r.lines[m.line]=m.node } }
    }
    r.lanes=memory_lane_model(lookup,catalog,ei,focus)
    append(&t.tracks,Memory_Track{}); append(&r.slots,Memory_Slot{})
    enter:=memory_step(&r,entry.body,"Entry"); enter.excerpt=entry.signature
    enter.source_span=entry.source; enter.source_span.end_offset=entry.body.pos.offset+1
    if g!=nil { if s:=scope_by_id(g,g.root_scope); s!=nil { enter.node=s.entry; t.by_node[s.entry]=0 } }
    r.depth=1
    for param,pi in entry.params {
        id:=memory_slot(&r,param.name,true); if id==0 { continue }
        typ:=param.type_name; r.slots[id].indirect=strings.has_prefix(typ,"^")
        if lookup.index.storage_parameters[{ei,pi}] {
            track:=memory_lane_inputs(&r,pi,param.name); if track==0 { track=memory_track(&r,param.name,"Procedure input","",0) }; t.tracks[track].incoming=true; memory_bind(&r,id,{track=track},0)
        }
    }
    if r.source_only && entry.value!=nil {
        if proc_lit,ok:=entry.value.derived.(^ast.Proc_Lit); ok && proc_lit.type.params!=nil {
            for field in proc_lit.type.params.list {
                for name in field.names {
                    track:=r.slots[memory_local(&r,name_of(name))].value.track
                    memory_source_reference(&r,name,0,track)
                }
            }
        }
    }
    for result in entry.results { if !body_unnamed_result(result.name) { _=memory_slot(&r,result.name,true) } }
    r.depth=0
    memory_block(&r,entry.body,true)
    for step in t.steps { if step.branch { t.has_branch=true; break } }
    if r.lanes.limited { t.message=strings.trim_space(cat("Procedure drawer · background search limited. ",t.message)) }
    return t
}

// Generated source is indexed in memory so unsaved graph edits and calls to
// sibling procedures have the same semantics as a projected source body.
memory_lane_catalog :: proc(root:string,files:[]^ast.File,base:^Catalog=nil,project_config:^Config=nil) -> ^Catalog {
    c:=new(Catalog); c.root=canonical_path(root)
    config:=Config{}
    if project_config!=nil { config=project_config^ }
    if config.odin_root=="" { config.odin_root=default_odin_root(config.compiler) }
    c.build_target=config.target; c.build_defines=config.defines[:]
    state:=Index_State{catalog=c,config=&config}
    packages:=make(map[string]Catalog_Package_Files)
    replaced:=make(map[string]bool)
    for file in files {
        path:=canonical_path(filepath.dir(file.fullpath))
        pkg:=packages[path]; pkg.path=path; pkg.found=true
        append(&pkg.files,Catalog_Parsed_File{file=file,fullpath=file.fullpath,ok=true,read=true,syntax_ready=true})
        packages[path]=pkg; replaced[canonical_path(file.fullpath)]=true
    }
    if base!=nil {
        config.target=base.build_target

        c.build_target=base.build_target; c.build_defines=base.build_defines
        for entry in base.entries {
            if entry.file!=nil && replaced[canonical_path(entry.file.fullpath)] { continue }
            append(&c.entries,entry)
        }
        for rel in base.relations { if !replaced[canonical_path(rel.source.file)] { append(&c.relations,rel) } }
    }
    for _,pkg in packages { local:=pkg; index_catalog_package(&state,&local) }
    resolve_index_references(&state)
    return c
}
memory_lane_catalog_entry :: proc(c:^Catalog,entry:^Catalog_Entry) -> (^Catalog,^Catalog_Entry) {
    if c!=nil && (entry.project_source || c.root!="") { return c,entry }
    local:=memory_lane_catalog(filepath.dir(entry.file.fullpath),[]^ast.File{entry.file})
    for &x in local.entries { if x.body==entry.body { return local,&x } }
    return local,nil
}
authored_memory_trace :: proc(p:^Project,g:^Graph,root:string,choices:map[int]bool,arms:map[int]int=nil,base:^Catalog=nil) -> Memory_Trace {
    files,diagnostics:=generate(p,root)
    for d in diagnostics { if d.graph==g.id || d.graph==0 { return Memory_Trace{message=d.message} } }
    target:=canonical_path(join_path(root,g.package_dir,graph_source_filename(g)))
    parsed_files:[dynamic]^ast.File; mappings:[]Source_Map; selected:^ast.File
    for file in files {
        parsed,err:=parse_source_file(file.path,file.content)
        if err!="" { return Memory_Trace{message=err} }
        append(&parsed_files,parsed)
        if canonical_path(file.path)==target { selected=parsed; mappings=file.mappings[:] }
    }
    c:=memory_lane_catalog(root,parsed_files[:],base,&p.config)
    for &entry in c.entries {
        if entry.file==selected && entry.name==g.name && entry.body!=nil {
            return memory_trace(g,&entry,choices,c,mappings,arms=arms)
        }
    }
    return Memory_Trace{message="No generated procedure body is available."}
}
