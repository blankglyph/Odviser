package engine

import ast "core:odin/ast"

// Type information needed for storage selection. Keep the original declaring
// file for every hop through a type alias or an imported field.
State_Type :: struct {
    record:^Catalog_Entry,
    pointers:int,
    element,map_key:^State_Type,
    fixed,is_slice,is_dynamic,scalar:bool,
}
State_Member :: struct {
    target:State_Target,
    typ:State_Type,
    route:string,
    via:[]State_Target,
    uncertain:bool,
}
State_Record :: struct {
    order,embedded:[dynamic]State_Member,
    inline_records:[dynamic]^Catalog_Entry,
}

state_symbol :: proc(b:^State_Builder,scope:^Catalog_Entry,x:^ast.Expr) -> ^Catalog_Entry {
    if x==nil { return nil }
    expr:=ast.unparen_expr(x)
    path,name:=scope.package_path,name_of(expr)
    if sel,ok:=expr.derived.(^ast.Selector_Expr); ok {
        path=b.c.navigation.body_imports[{scope.file,name_of(sel.expr)}]
        name=sel.field.name
    }
    if path=="" || name=="" { return nil }
    return b.names[{path,name}]
}

state_decl_type :: proc(b:^State_Builder,d:^Catalog_Entry,depth:=0) -> State_Type {
    if d==nil || depth>64 { return {} }
    if typ,ok:=b.types[d]; ok { return typ }
    b.types[d]={} // break alias and initializer cycles
    t:State_Type
    if d.kind==.Global {
        if d.declared_type!=nil { t=state_type(b,d,d.declared_type,depth+1) }
        else if d.value!=nil {
            r:=State_Reader{b=b,entry=d}
            t=state_infer(&r,d.value,depth+1)
        }
    } else if d.kind==.Type || d.kind==.Constant {
        if d.value!=nil {
            #partial switch n in ast.unparen_expr(d.value).derived {
            case ^ast.Enum_Type: t.scalar=true
            case ^ast.Struct_Type: t.record=d
            case ^ast.Distinct_Type:
                if _,ok:=n.type.derived.(^ast.Struct_Type); ok { t.record=d }
            case: t=state_type(b,d,d.value,depth+1)
            }
        }
    }
    b.types[d]=t
    return t
}

state_type :: proc(b:^State_Builder,scope:^Catalog_Entry,x:^ast.Expr,depth:=0) -> State_Type {
    if x==nil || depth>64 { return {} }
    #partial switch n in ast.unparen_expr(x).derived {
    case ^ast.Ident,^ast.Selector_Expr:
        d:=state_symbol(b,scope,x)
        if d==nil {
            switch name_of(x) {
            case "int","uint","uintptr","rune","byte","bool","string","typeid",
                 "i8","i16","i32","i64","i128","u8","u16","u32","u64","u128",
                 "f16","f32","f64","b8","b16","b32","b64": return {scalar=true}
            }
        }
        return state_decl_type(b,d,depth+1)
    case ^ast.Helper_Type: return state_type(b,scope,n.type,depth+1)
    case ^ast.Pointer_Type:
        t:=state_type(b,scope,n.elem,depth+1); t.pointers+=1; return t
    case ^ast.Array_Type,^ast.Dynamic_Array_Type,^ast.Fixed_Capacity_Dynamic_Array_Type,^ast.Map_Type,^ast.Multi_Pointer_Type:
        t:=State_Type{element=new(State_Type)}
        elem:^ast.Expr
        #partial switch a in ast.unparen_expr(x).derived {
        case ^ast.Array_Type: elem=a.elem; t.fixed=a.len!=nil; t.is_slice=a.len==nil
        case ^ast.Dynamic_Array_Type: elem=a.elem; t.is_dynamic=true
        case ^ast.Fixed_Capacity_Dynamic_Array_Type: elem=a.elem; t.fixed=true; t.is_dynamic=true
        case ^ast.Multi_Pointer_Type: elem=a.elem
        case ^ast.Map_Type:
            elem=a.value
            t.map_key=new(State_Type)
            t.map_key^=state_type(b,scope,a.key,depth+1)
        }
        t.element^=state_type(b,scope,elem,depth+1)
        return t
    }
    return {}
}

// Compare the storage information used by selectors, including independently
// constructed element types. Agreement never identifies either arm's root.
state_same_storage_type :: proc(a,b:State_Type) -> bool {
    if a==b { return true }
    if a.record!=b.record || a.pointers!=b.pointers || a.fixed!=b.fixed { return false }
    if a.element==nil || b.element==nil || (a.map_key==nil)!=(b.map_key==nil) { return false }
    if a.map_key!=nil && !state_same_storage_type(a.map_key^,b.map_key^) { return false }
    return state_same_storage_type(a.element^,b.element^)
}

state_inline_record :: proc(t:State_Type) -> ^Catalog_Entry {
    typ:=t
    for typ.pointers==0 && typ.fixed && typ.element!=nil { typ=typ.element^ }
    return typ.record if typ.pointers==0 else nil
}

state_structure :: proc(d:^Catalog_Entry) -> ^ast.Struct_Type {
    if d==nil || d.value==nil { return nil }
    x:=ast.unparen_expr(d.value)
    if distinct_type,ok:=x.derived.(^ast.Distinct_Type); ok { x=distinct_type.type }
    structure,_:=x.derived.(^ast.Struct_Type)
    return structure
}

state_record :: proc(b:^State_Builder,d:^Catalog_Entry,depth:=0) -> ^State_Record {
    if d==nil || depth>64 { return nil }
    if rec,ok:=b.records[d]; ok { return rec }
    structure:=state_structure(d)
    if structure==nil || structure.fields==nil { return nil }
    rec:=new(State_Record); b.records[d]=rec
    for field in structure.fields.list {
        typ:=state_type(b,d,field.type)
        if child:=state_inline_record(typ); child!=nil {
            append(&rec.inline_records,child)
            state_record(b,child,depth+1)
        }
        for id in field.names {
            name:=name_of(id)
            member:=State_Member{target={d,name},typ=typ,route=name}
            append(&rec.order,member)
            if name=="" || name=="_" { continue }
            if member.target in b.fields { b.fields[member.target]={uncertain=true} }
            else { b.fields[member.target]=member }
            if .Using in field.flags { append(&rec.embedded,member) }
        }
    }
    return rec
}

// Explicit members take precedence. Two promoted routes are ambiguous even
// when both reach the same declaration. Cache only completed lookups.
state_member :: proc(b:^State_Builder,d:^Catalog_Entry,name:string,depth:=0) -> State_Member {
    if d==nil || name=="" || depth>32 { return {uncertain=true} }
    key:=State_Target{d,name}
    if member,ok:=b.fields[key]; ok { return member }
    if member,ok:=b.promoted[key]; ok { return member }
    rec:=state_record(b,d)
    if rec==nil { return {uncertain=true} }
    if member,ok:=b.fields[key]; ok { return member }
    b.promoted[key]={uncertain=true}
    result:State_Member
    for base in rec.embedded {
        member:=state_member(b,base.typ.record,name,depth+1)
        if member.uncertain { return {uncertain=true} }
        if member.target.owner==nil { continue }
        if result.target.owner!=nil { return {uncertain=true} }
        result=member; result.route=cat(base.route,".",member.route)
        result.via=make([]State_Target,len(member.via)+1)
        result.via[0]=base.target
        copy(result.via[1:],member.via)
    }
    b.promoted[key]=result
    return result
}
