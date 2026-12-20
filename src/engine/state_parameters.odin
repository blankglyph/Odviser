package engine

import "base:runtime"
import ast "core:odin/ast"
import "core:slice"
import "core:time"

// Keys borrow a declaration from the same catalog generation as State_Index.
// Position counts all input slots, including ordinary by-value inputs.
State_Parameter_Key :: struct { entry:^Catalog_Entry, position:int }
State_Parameter_Effect :: enum { Unknown, Read_Only, Direct, Indirect }
State_Parameter_Reason :: enum u8 {
    None, Alias, Store, Return, Call, Range, Unresolved, Unsupported, Incomplete, Limit,
}
State_Parameter_Step :: struct {
    kind:enum u8 { Field, Dereference, Element, Slice },
    through:bool, // crosses a reference, even in a copied record
    field:State_Target, // original declaring type and member, including promoted fields
}
// Share a byte so model evidence does not enlarge every use and alias edge.
State_Parameter_Origin :: bit_field u8 {
    projection:enum u8 { Value, Address, Local } | 2,
    model:State_Model_Package | 3,
}
State_Parameter_Use :: struct {
    token:^ast.Node,
    path:[]State_Parameter_Step,
    kind:State_Access_Kind,
    reason:State_Parameter_Reason,
    conditional,deferred,via_alias:bool,
    using origin:State_Parameter_Origin,
    result:u16, // one-based pointer or slice result carrying this origin
    call:u32, // one-based argument while building, resolved call in the index
    returned:State_Return_Link,
    alias_offset:u32, // one-based source byte of the last local transfer
}
State_Parameter :: struct {
    key:State_Parameter_Key,
    binding:Source_Location,
    effect:State_Parameter_Effect,
    uses:[]State_Parameter_Use,
    proof:[State_Call_Fact]State_Call_Proof,
    indirect:State_Call_Proof, // independent of direct stores and uncertainty
    direct:u32,
    returns_alias:bool,
}
State_Parameter_Draft :: struct {
    key:State_Parameter_Key,
    binding:Source_Location,
    uses:[dynamic]State_Parameter_Use,
    limited:bool,
}

// Optional driver instrumentation. No clock reads in normal editor builds.
State_Parameter_Profile :: struct {
    collect,publish,solve,propagate:time.Duration,
    resolved,unresolved,visits,facts:int,
    edges,merges,largest,limits:int,
    returns,projections:int,
    model_reads,model_writes:int,
    scratch:runtime.Allocator,
    storage:runtime.Allocator, // optional tracking wrapper over the index allocator
}

state_parameter_query :: proc(index:^State_Index,key:State_Parameter_Key) -> (^State_Parameter,State_Query_Status) {
    if index==nil || index.catalog==nil { return nil,.Unavailable }
    c:=index.catalog
    if index.cancelled || c.cancelled { return nil,.Cancelled }
    if c.syntax_stale { return nil,.Stale }
    if !index.ready || c.syntax_pending { return nil,.Unavailable }
    // Never dereference a key until membership has been established.
    i,ok:=index.by_parameter[key]
    if !ok { return nil,.Invalid }
    return &index.parameters[i],.Ready
}

state_parameter_declare :: proc(r:^State_Reader,v:State_Value,position:int) {
    if v.typ.pointers==0 && !v.typ.is_slice { return }
    profile:=r.b.options.parameter_profile
    start:time.Tick
    if profile!=nil { start=time.tick_now() }
    defer if profile!=nil { profile.collect+=time.tick_since(start) }
    p:=new(State_Parameter_Draft)
    p^={key={r.entry,position},binding=location(v.token)}
    append(&r.b.parameters,p)
}

// This is a scratch path. An expression can share a receiver with a subsequent
// access (notably a using statement), so never append into a shared prefix.
state_parameter_step :: proc(r:^State_Reader,v:^State_Value,step:State_Parameter_Step) {
    if v.root!=.Parameter && v.alias==nil || r.first_parameter==len(r.b.parameters) { return }
    // Implicitly indexing through ^[]T crosses both the pointer and
    // the slice. Only the first crossing is local for &copied_slice.
    if (step.kind==.Element || step.kind==.Slice) && v.typ.pointers>0 && v.typ.element!=nil {
        state_parameter_step(r,v,{kind=.Dereference})
        v.typ.pointers-=1
    }
    context.allocator=r.b.aliases if v.alias!=nil else context.allocator // local paths only live through the solve
    profile:=r.b.options.parameter_profile
    start:time.Tick
    if profile!=nil { start=time.tick_now() }
    defer if profile!=nil { profile.collect+=time.tick_since(start) }
    path:=make([]State_Parameter_Step,len(v.steps)+1)
    copy(path,v.steps)
    item:=step
    item.through=v.typ.pointers>0 || item.kind==.Dereference ||
        (item.kind==.Element || item.kind==.Slice) && !v.typ.fixed
    path[len(v.steps)]=item
    v.steps=path
}

state_parameter_field :: proc(r:^State_Reader,v:^State_Value,m:State_Member) {
    if v.root!=.Parameter && v.alias==nil { return }
    for field in m.via {
        state_parameter_step(r,v,{kind=.Field,field=field})
        v.typ=r.b.fields[field].typ
    }
    state_parameter_step(r,v,{kind=.Field,field=m.target})
}

// Only the terminal use consumes the value. Reading a pointer to select a
// scalar field doesn't forward the pointer. Taking an address isn't a store.
state_parameter_use :: proc(r:^State_Reader,v:State_Value,kind:State_Access_Kind,problem:=State_Parameter_Reason.None,call:u32=0,result:u16=0,model:=State_Model_Package.None) {
    if v.token==nil || r.first_parameter==len(r.b.parameters) { return }
    if v.alias!=nil {
        state_alias_use(r,v,kind,problem,call,result,model)
        return
    }
    if v.root!=.Parameter { return }
    profile:=r.b.options.parameter_profile
    start:time.Tick
    if profile!=nil { start=time.tick_now() }
    defer if profile!=nil { profile.collect+=time.tick_since(start) }
    for p in r.b.parameters[r.first_parameter:] {
        if p.binding.offset!=v.offset { continue }
        reason:=problem
        if reason==.None && result==0 {
            if kind==.Write || kind==.Read_Write {
                // A parameter binding itself isn't writable caller storage.
                if len(v.steps)==0 { reason=.Unsupported }
            } else if kind==.Address || v.typ.pointers>0 || !v.typ.scalar {
                reason=r.reason
            }
        }
        use:=State_Parameter_Use{token=v.token,path=v.steps,kind=kind,reason=reason,
            conditional=r.conditional,deferred=r.deferred,call=call,result=result,origin={model=model}}
        if kind==.Address { use.projection=.Address }
        append(&p.uses,use)
        return
    }
}

// For an incomplete subtree with no reliable root, every input of this
// procedure remains possible. Never disqualify unrelated procedures.
state_parameter_incomplete :: proc(r:^State_Reader,node:^ast.Node) {
    for p in r.b.parameters[r.first_parameter:] {
        append(&p.uses,State_Parameter_Use{token=node,kind=.Read,reason=.Incomplete,
            conditional=r.conditional,deferred=r.deferred})
    }
}

state_parameter_walk :: proc(r:^State_Reader,node:^ast.Node,reason:State_Parameter_Reason) {
    old:=r.reason
    r.reason=reason
    state_walk(r,node)
    r.reason=old
}

// Publish compact immutable arrays. Only tokens and field identities borrow
// catalog storage. No slices into the reader's scratch arena survive.
state_publish_parameters :: proc(b:^State_Builder,index:^State_Index,scratch:runtime.Allocator) {
    if len(b.parameters)==0 { return }
    profile:=b.options.parameter_profile
    start:time.Tick
    if profile!=nil { start=time.tick_now() }
    defer if profile!=nil { profile.publish+=time.tick_since(start) }
    total:=0
    index.parameter_path_limit=b.options.alias_depth
    for draft in b.parameters {
        if state_stopping(b) { return }
        total+=len(draft.uses)
    }
    context.allocator=profile.storage if profile!=nil && profile.storage.procedure!=nil else context.allocator
    index.parameters=make([]State_Parameter,len(b.parameters))
    index.by_parameter=make(map[State_Parameter_Key]int,len(b.parameters))
    uses:=make([]State_Parameter_Use,total)
    // The most recent path ending at each step is a candidate across
    // procedures. Compare the entire path, including reference crossings.
    recent:=make(map[State_Parameter_Step][]State_Parameter_Step,allocator=scratch)
    for draft,i in b.parameters {
        if i%256==0 && state_stopping(b) { return }
        p:=&index.parameters[i]
        index.by_parameter[draft.key]=i
        p^={key=draft.key,binding=draft.binding,effect=.Read_Only,uses=uses[:len(draft.uses)]}
        uses=uses[len(draft.uses):]
        copy(p.uses,draft.uses[:])
        for &u in p.uses {
            if u.model!=.None && profile!=nil {
                if u.kind==.Read { profile.model_reads+=1 } else { profile.model_writes+=1 }
            }
            if u.result!=0 {
                p.returns_alias=true
                if profile!=nil { profile.returns+=1 }
            }
            if len(u.path)==0 { u.path=nil; continue }
            last:=u.path[len(u.path)-1]
            _,previous,_,_:=map_entry(&recent,last)
            if !slice.equal(previous^,u.path) { previous^=slice.clone(u.path) }
            u.path=previous^
        }
    }
}
