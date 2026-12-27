package engine

import ast "core:odin/ast"

// Paths are for display. The binding offset, declaring catalog entry and
// target are the identities. A pointer expression alone is never a store.
State_Value :: struct {
    typ:State_Type,
    steps:[]State_Parameter_Step,
    alias:^State_Alias,
    procedure:^Catalog_Entry, // immutable local procedure literal
    root:State_Root,
    offset:int,
    path:string,
    target:State_Target,
    token:^ast.Node,
    indirect,using_fields:bool,
}
State_Reader :: struct {
    b:^State_Builder,
    entry:^Catalog_Entry,
    locals:[dynamic]State_Value,
    procedures:^State_Procedure_Scope,
    conditional,deferred:bool,
    returns:int,
    result_access:bool,
    first_parameter:int,
    reason:State_Parameter_Reason,
    flow:State_Alias_Flow,
    selector_call:^ast.Call_Expr,
    outputs:[dynamic][]^State_Alias,
}

state_gap :: proc(r:^State_Reader,node:^ast.Node,reason:string) {
    append(&r.b.gaps,State_Gap{entry=r.entry,source=location(node),reason=reason})
}

// Observe the receiver before projecting a field, even when "using" hides
// the receiver's name. A deferred access sees later rebindings of this slot.
state_local_use :: proc(r:^State_Reader,local:^State_Value,use:^ast.Node,address:bool) -> State_Value {
    v:=local^
    if use==nil { return v }
    // A defer or a saved address can observe a named result after the
    // return expression assigns it. Keep that escape unresolved.
    if v.root==.Result { r.result_access=true }
    if r.deferred { v.alias=state_alias_watch(r,v,use,delayed=true) }
    // Preserve the path of an addressed local even before its first
    // assignment, e.g. slot := &copy.next; copy = p^.
    if address && v.root==.Local && v.alias==nil && state_reference(v.typ) && r.first_parameter<len(r.b.parameters) {
        v.alias=new(State_Alias,r.b.aliases)
    }
    return v
}

state_local :: proc(r:^State_Reader,name:string,use:^ast.Node=nil,address:=false) -> (State_Value,bool) {
    if name=="" { return {},false }
    for i:=len(r.locals)-1; i>=0; i-=1 {
        local:=&r.locals[i]
        if local.path==name { return state_local_use(r,local,use,address),true }
        if local.using_fields {
            member:=state_member(r.b,local.typ.record,name)
            if member.uncertain {
                if use!=nil { state_parameter_incomplete(r,use) }
                return {},true
            }
            if member.target.owner!=nil {
                v:=state_local_use(r,local,use,address)
                state_parameter_field(r,&v,member)
                v.typ=member.typ; v.target=member.target
                v.path=cat(v.path,".",member.route)
                return v,true
            }
        }
    }
    for scope:=r.procedures; scope!=nil; scope=scope.parent {
        if d,ok:=scope.names[name]; ok {
            return {root=.Local,path=name,typ={scalar=true},procedure=d},true
        }
    }
    return {},false
}

state_binding :: proc(x:^ast.Expr,typ:State_Type,root:State_Root) -> State_Value {
    if x==nil { return {} }
    return {typ=typ,root=root,offset=x.pos.offset,path=name_of(x),token=x}
}

state_global :: proc(r:^State_Reader,d:^Catalog_Entry,token:^ast.Node) -> State_Value {
    name:=r.b.globals[{d.file,d.source.offset,d.name}]
    offset:=d.source.offset
    if name!=nil { offset=name.pos.offset }
    return {typ=state_decl_type(r.b,d),root=.Global,offset=offset,path=d.name,target={d,""},token=token}
}

state_record_site :: proc(r:^State_Reader,v:State_Value,kind:State_Access_Kind,value:^ast.Expr=nil,assignment:^ast.Assign_Stmt=nil) {
    if v.token==nil || v.path=="" || v.path=="_" { return }
    replaced:^Catalog_Entry
    if kind==.Write || kind==.Read_Write { replaced=state_inline_record(v.typ) }
    if replaced!=nil { state_record(r.b,replaced) }
    if v.target.owner==nil && !v.indirect && replaced==nil { return }
    site:=new(State_Site)
    site^={
        entry=r.entry,source=location(v.token),target=v.target,kind=kind,
        root=v.root,root_offset=v.offset,path=v.path,replaced=replaced,
        assignment=assignment,value=value,
        conditional=r.conditional,deferred=r.deferred,
    }
    append(&r.b.sites,site)
}

state_infer :: proc(r:^State_Reader,x:^ast.Expr,depth:=0) -> State_Type {
    return state_value(r,x,false,depth).typ
}

state_result_type :: proc(b:^State_Builder,d:^Catalog_Entry,position:int) -> State_Type {
    if d==nil || d.value==nil { return {} }
    lit,ok:=d.value.derived.(^ast.Proc_Lit)
    if !ok || lit.type.results==nil { return {} }
    pos:=position
    for f in lit.type.results.list {
        pos-=max(1,len(f.names))
        if pos<0 { return state_type(b,d,f.type) }
    }
    return {}
}

state_unshadowed :: proc(r:^State_Reader,x:^ast.Expr) -> ^Catalog_Entry {
    if x==nil { return nil }
    expr:=ast.unparen_expr(x)
    name:=name_of(expr)
    if sel,ok:=expr.derived.(^ast.Selector_Expr); ok { name=name_of(sel.expr) }
    if v,local:=state_local(r,name); local {
        if _,plain:=expr.derived.(^ast.Ident); plain { return v.procedure }
        return nil
    }
    return state_symbol(r.b,r.entry,expr)
}

// Keep the common storage type without choosing an origin at a runtime
// branch. The visitor evaluates the guard and both conditional arms once.
state_choice :: proc(r:^State_Reader,expr,left,right:^ast.Expr,emit:bool,depth:int) -> State_Value {
    if emit { state_walk(r,expr) }
    typ:=state_infer(r,left,depth+1)
    if !state_same_storage_type(typ,state_infer(r,right,depth+1)) { return {} }
    return {typ=typ,root=.Temporary,path=source_slice(r.entry.file,expr),offset=expr.pos.offset}
}

// With emit=false this is a side-effect-free type lookup. Otherwise evaluate
// each receiver, index and call argument once, leaving the final access to the
// caller. Selecting an inline subfield doesn't read the entire enclosing value.
state_value :: proc(r:^State_Reader,x:^ast.Expr,emit:bool,depth:=0,address:=false,tuple:^[]^State_Alias=nil) -> State_Value {
    if x==nil { return {} }
    if depth>64 {
        if emit { state_gap(r,x,"Expression nesting limit"); state_parameter_incomplete(r,x) }
        return {}
    }
    b:=r.b; expr:=ast.unparen_expr(x)
    #partial switch n in expr.derived {
    case ^ast.Implicit:
        // The implicit context belongs to the compiler's runtime collection.
        // An unrelated project declaration named Context is not a substitute.
        return {typ=state_decl_type(b,b.context_record),root=.Context,path="context",token=n}
    case ^ast.Ident:
        if v,local:=state_local(r,n.name,n if emit else nil,address); local {
            v.token=n
            return v
        }
        key:=Catalog_Name{r.entry.package_path,n.name}
        if d,ok:=b.names[key]; ok {
            if d==nil {
                if emit { state_gap(r,n,"Ambiguous declaration") }
            } else if d.kind==.Global { return state_global(r,d,n) }
        }
    case ^ast.Selector_Expr:
        alias:=name_of(n.expr)
        if _,local:=state_local(r,alias); !local && alias!="" {
            if path,imported:=b.c.navigation.body_imports[{r.entry.file,alias}]; imported {
                d:=b.names[{path,n.field.name}]
                if d==nil {
                    if emit { state_gap(r,n.field,"Unresolved package member") }
                } else if d.kind==.Global { return state_global(r,d,n.field) }
                return {}
            }
        }
        if d:=state_unshadowed(r,n.expr); d!=nil && d.kind==.Type { return {} }
        v:=state_value(r,n.expr,emit,depth+1,address)
        if emit && v.typ.pointers>0 { state_record_site(r,v,.Read) }
        m:=state_member(b,v.typ.record,n.field.name)
        if m.target.owner==nil || m.uncertain {
            if emit {
                state_gap(r,n.field,"Unresolved or ambiguous field")
                v.token=n.field
                state_parameter_use(r,v,.Read,.Unresolved)
            }
            return {}
        }
        if emit { state_parameter_field(r,&v,m); v.path=cat(v.path,".",m.route) }
        v.typ=m.typ; v.target=m.target; v.token=n.field
        return v
    case ^ast.Deref_Expr:
        v:=state_value(r,n.expr,emit,depth+1,address)
        if emit { state_record_site(r,v,.Read); state_parameter_step(r,&v,{kind=.Dereference}); v.path=cat(v.path,"^") }
        if v.typ.pointers>0 { v.typ.pointers-=1 } else { v.typ={} }
        v.target={}; v.token=n; v.indirect=true
        return v
    case ^ast.Slice_Expr:
        // A slice of a local fixed array keeps referring to the slot
        // when the owner is replaced, including during a range loop.
        v:=state_value(r,n.expr,emit,depth+1,emit || address)
        if emit {
            if v.typ.fixed { v.alias=state_alias_watch(r,v,n) }
            state_record_site(r,v,.Read)
            state_walk(r,n.low); state_walk(r,n.high)
            state_parameter_step(r,&v,{kind=.Slice})
            v.path=cat(v.path,"[:]")
        }
        // Keep the receiver's binding, but a slice no longer contains its
        // elements inline. The receiver read was already emitted above.
        return {typ={element=v.typ.element,is_slice=true},root=v.root,offset=v.offset,path=v.path,steps=v.steps,alias=v.alias}
    case ^ast.Index_Expr:
        v:=state_value(r,n.expr,emit,depth+1,address)
        if emit {
            state_record_site(r,v,.Read)
            state_walk(r,n.index)
            state_parameter_step(r,&v,{kind=.Element})
            v.path=cat(v.path,"[]")
        }
        v.typ=v.typ.element^ if v.typ.element!=nil else State_Type{}
        v.target={}; v.token=n; v.indirect=true
        return v
    case ^ast.Unary_Expr:
        if n.op.text=="&" {
            v:=state_value(r,n.expr,emit,depth+1,address=true)
            if emit {
                v.alias=state_alias_watch(r,v,n)
                state_parameter_use(r,v,.Address); state_record_site(r,v,.Address)
            }
            v.typ.pointers+=1; v.target={}; v.token=nil
            return v
        }
        if emit { state_walk(r,n.expr) }
    case ^ast.Ternary_If_Expr:
        return state_choice(r,expr,n.x,n.y,emit,depth)
    case ^ast.Ternary_When_Expr:
        scope:=Body_Projection{catalog=b.c,entry=r.entry,frame= -1}
        switch body_when_choice(&scope,n.cond) {
        case .Yes: return state_value(r,n.x,emit,depth+1)
        case .No: return state_value(r,n.y,emit,depth+1)
        case .Unknown: return state_choice(r,expr,n.x,n.y,emit,depth)
        }
    case ^ast.Call_Expr:
        callee:=ast.unparen_expr(n.expr)
        if callee==nil { return {} }
        typ:State_Type
        args:=n.args
        reason:=State_Parameter_Reason.Call
        target:^Catalog_Entry
        model:State_Call_Model
        analyze:=emit && n!=r.selector_call && r.first_parameter<len(b.parameters)
        // Odin parses (^pkg.Type)(raw) as a call with a type callee.
        #partial switch _ in callee.derived {
        case ^ast.Pointer_Type,^ast.Multi_Pointer_Type:
            typ=state_type(b,r.entry,callee)
        case:
            d:=state_unshadowed(r,callee)
            if analyze && d!=nil && !d.conditional {
                if pkg:=b.libraries[d.package_path]; pkg!=.None { model=state_library_model(pkg,d) }
            }
            if d!=nil && d.kind==.Procedure && d.body!=nil && n!=r.selector_call { target=d }
            if d!=nil && d.kind==.Type { typ=state_decl_type(b,d) }
            else if d!=nil && (d.kind==.Procedure || d.kind==.Foreign) { typ=state_result_type(b,d,0) }
            else if name:=name_of(callee); name!="" && d==nil {
                key:=Catalog_Name{r.entry.package_path,name}
                if _,local:=state_local(r,name); !local && key not_in b.names {
                    switch name {
                    case "type_of","size_of","align_of","offset_of","offset_of_member","typeid_of":
                        return {} // compile-time operands, not runtime reads
                    case "len","cap": reason=.None
                    case "make","new":
                        if len(args)>0 {
                            typ=state_type(b,r.entry,args[0])
                            if name=="new" { typ.pointers+=1 }
                            args=args[1:] // the type operand is not evaluated
                        }
                    case:
                        if _,plain:=callee.derived.(^ast.Ident); analyze && plain { model=state_builtin_model(name) }
                    }
                }
            }
            if emit { state_walk(r,n.expr) }
        }
        v:=State_Value{typ=typ,root=.Temporary,path=source_slice(r.entry.file,n),offset=n.pos.offset}
        if emit {
            first:=len(b.arguments)
            for arg,i in args {
                if model.pkg!=.None {
                    if !state_model_argument(r,model,target,callee,arg,i) { state_parameter_walk(r,arg,.Call) }
                    continue
                }
                if target!=nil && r.first_parameter<len(b.parameters) && state_call_argument(r,n,target,arg,i) { continue }
                state_parameter_walk(r,arg,reason)
            }
            if target!=nil && first<len(b.arguments) && len(target.results)>0 {
                outputs:=state_call_outputs(r,n,target,typ,first)
                state_deferred_results(r,n,target,outputs)
                if tuple!=nil { tuple^=outputs }
                if len(outputs)>0 {
                    v.alias=outputs[0]
                    if v.alias!=nil { v.token=n }
                    if tuple==nil {
                        // No consumer for additional results in this context.
                        for output in outputs[1:] {
                            state_alias_link(r,output,nil,{token=n,reason=.Unsupported,via_alias=true})
                        }
                    }
                }
            }
        }
        return v
    case ^ast.Comp_Lit:
        v:=State_Value{typ=state_type(b,r.entry,n.type),root=.Temporary,path=source_slice(r.entry.file,n.type),offset=n.pos.offset}
        if emit { state_literal(r,n,v) }
        return v
    case ^ast.Type_Cast:
        if emit { state_parameter_walk(r,n.expr,.Unsupported) }
        return {typ=state_type(b,r.entry,n.type),root=.Temporary,path=source_slice(r.entry.file,n),offset=n.pos.offset}
    case ^ast.Type_Assertion:
        if emit { state_parameter_walk(r,n.expr,.Unsupported) }
        return {typ=state_type(b,r.entry,n.type),root=.Temporary,path=source_slice(r.entry.file,n),offset=n.pos.offset}
    case:
        if emit { state_walk(r,expr) }
    }
    return {}
}

state_rhs :: proc(r:^State_Reader,x:^ast.Expr,destination:State_Value) {
    if x==nil { return }
    if lit,ok:=ast.unparen_expr(x).derived.(^ast.Comp_Lit); ok {
        v:=destination
        if lit.type!=nil { v.typ=state_type(r.b,r.entry,lit.type) }
        state_literal(r,lit,v)
    } else { state_walk(r,x) }
}

state_literal :: proc(r:^State_Reader,lit:^ast.Comp_Lit,v:State_Value) {
    rec:=state_record(r.b,v.typ.record)
    for elem,i in lit.elems {
        m:State_Member
        token,value:=elem,elem
        if f,ok:=elem.derived.(^ast.Field_Value); ok {
            token=f.field; value=f.value
            if rec!=nil { m=state_member(r.b,v.typ.record,name_of(f.field)) }
            else if v.typ.map_key!=nil || name_of(f.field)=="" { state_walk(r,f.field) }
            else if v.typ.element==nil { state_gap(r,f.field,"Unknown literal type") }
        } else if rec!=nil && i<len(rec.order) { m=rec.order[i] }
        child:=v; child.token=token; child.target=m.target; child.typ=m.typ
        if m.target.owner!=nil && !m.uncertain {
            child.path=cat(v.path,".",m.route)
            state_record_site(r,child,.Initialize,value)
        } else if v.typ.element!=nil {
            child.typ=v.typ.element^; child.path=cat(v.path,"[]")
        } else if rec!=nil { state_gap(r,token,"Unresolved literal member") }
        state_rhs(r,value,child)
    }
}
