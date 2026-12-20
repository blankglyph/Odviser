package engine

import ast "core:odin/ast"

// A model is evidence at the call site. Keep only the package tag and the
// exact operation token in published uses, including those reached by aliases.
State_Model_Package :: enum u8 { None, Builtin, Slice, Bytes, Mem, Sync }

state_model_package :: proc(pkg:State_Model_Package) -> string {
    switch pkg {
    case .None: return ""
    case .Builtin: return "builtin"
    case .Slice: return "core:slice"
    case .Bytes: return "core:bytes"
    case .Mem: return "core:mem"
    case .Sync: return "core:sync"
    }
    return ""
}

State_Model_Operand :: enum u8 {
    Opaque, Array, Slice_Read, Slice_Write, Slice_Update, Copy_Source,
    Load, Store, Atomic_Update, Lock,
}
State_Call_Model :: struct {
    pkg:State_Model_Package,
    first,second:State_Model_Operand,
}

state_builtin_model :: proc(name:string) -> State_Call_Model {
    switch name {
    case "append","append_elem","append_elems","append_elem_string","append_string",
         "clear","ordered_remove","unordered_remove","remove_range",
         "reserve","non_zero_reserve","resize","non_zero_resize":
        return {.Builtin,.Array,.Opaque}
    case "copy","copy_slice","copy_from_string","copy_from_string16":
        return {.Builtin,.Slice_Write,.Copy_Source}
    }
    return {}
}

// The package comes from the resolved declaration's directory under the
// configured Odin root. A local, ambiguous or missing target has no model.
// Deliberately omit callback variants and functions returning borrowed views.
state_library_model :: proc(pkg:State_Model_Package,d:^Catalog_Entry) -> State_Call_Model {
    if d.kind==.Constant && pkg==.Sync {
        // sync re-exports intrinsics. A load may return an alias, so only
        // accept a single indirection to a known scalar (checked below).
        switch d.name {
        case "atomic_load","atomic_load_explicit": return {pkg,.Load,.Opaque}
        case "atomic_store","atomic_store_explicit": return {pkg,.Store,.Opaque}
        case "atomic_add","atomic_add_explicit","atomic_sub","atomic_sub_explicit":
            return {pkg,.Atomic_Update,.Opaque}
        }
    }
    if d.kind!=.Procedure || d.body==nil { return {} }
    #partial switch pkg {
    case .Slice:
        switch d.name {
        case "reverse","sort","swap","rotate_left","rotate_right": return {pkg,.Slice_Update,.Opaque}
        case "swap_between","swap_with_slice": return {pkg,.Slice_Update,.Slice_Update}
        case "zero","fill": return {pkg,.Slice_Write,.Opaque}
        case "equal","simple_equal","prefix_length","suffix_length": return {pkg,.Slice_Read,.Slice_Read}
        case "contains","count","linear_search","linear_search_reverse","is_sorted":
            return {pkg,.Slice_Read,.Opaque}
        case "clone","clone_to_dynamic": return {pkg,.Copy_Source,.Opaque}
        }
    case .Bytes:
        switch d.name {
        case "compare","contains","equal","equal_fold","has_prefix","has_suffix","index","last_index","count":
            return {pkg,.Slice_Read,.Slice_Read}
        case "index_byte","last_index_byte","rune_count","clone": return {pkg,.Slice_Read,.Opaque}
        }
    case .Mem:
        if d.name=="compare" { return {pkg,.Slice_Read,.Slice_Read} }
    case .Sync:
        switch d.name {
        case "mutex_lock","mutex_try_lock","mutex_unlock": return {pkg,.Lock,.Opaque}
        }
    }
    return {}
}

state_model_argument :: proc(r:^State_Reader,model:State_Call_Model,target:^Catalog_Entry,callee,arg:^ast.Expr,i:int) -> bool {
    position:=i
    if field,named:=arg.derived.(^ast.Field_Value); named {
        label:=name_of(field.field)
        if target!=nil {
            position=cleanup_argument_position(target.params[:],nil,i,label)
        } else if model.first==.Array {
            if label!="array" { return false }
            position=0
        } else if label=="dst" { position=0 }
        else if label=="src" && model.pkg==.Builtin { position=1 }
        else { return false }
    }
    if position<0 || position>1 { return false }
    role:=model.first if position==0 else model.second
    if role==.Opaque { return false }
    operand:=ast.unparen_expr(memory_argument(arg))
    if operand==nil { return false }
    source:=operand
    kind:=State_Access_Kind.Read
    if ref,ok:=operand.derived.(^ast.Unary_Expr); ok && ref.op.text=="&" {
        source=ast.unparen_expr(ref.expr)
        if source==nil { return false }
        kind=.Address
    }
    #partial switch _ in source.derived {
    case ^ast.Ident,^ast.Selector_Expr,^ast.Deref_Expr,^ast.Index_Expr,^ast.Call_Expr,^ast.Slice_Expr:
    case: return false
    }
    t:=state_infer(r,operand)
    switch role {
    case .Opaque: return false
    case .Array:
        if !t.is_dynamic || t.pointers!=1 { return false }
    case .Lock:
        if t.pointers!=1 { return false }
    case .Load,.Store,.Atomic_Update:
        if t.pointers!=1 || !t.scalar { return false }
    case .Slice_Read,.Slice_Write,.Slice_Update,.Copy_Source:
        if !t.is_slice || t.pointers!=0 { return false }
        // A shallow copy of pointers or records can publish a reference
        // into the destination. Its source must retain the ordinary gap.
        if role==.Copy_Source && (t.element==nil || state_reference(t.element^)) { return false }
    }

    // Evaluate once and preserve all textual sites. Only the terminal
    // operand is covered by the model. Nested calls keep their own effects.
    old:=r.reason; r.reason=.Call; defer r.reason=old
    v:=state_value(r,source,true,address=kind==.Address)
    if kind==.Address { v.alias=state_alias_watch(r,v,source) }
    state_record_site(r,v,kind)
    r.reason=.None
    if kind==.Address || role==.Array { state_parameter_use(r,v,kind) }
    if t.is_slice && t.pointers==0 {
        state_parameter_step(r,&v,{kind=.Element})
    } else if kind==.Read {
        state_parameter_step(r,&v,{kind=.Dereference})
        v.typ.pointers-=1
    }
    v.token=callee
    if sel,ok:=callee.derived.(^ast.Selector_Expr); ok { v.token=sel.field }
    action:=State_Access_Kind.Read_Write
    #partial switch role {
    case .Copy_Source,.Slice_Read,.Load: action=.Read
    case .Slice_Write,.Store: action=.Write
    }
    state_parameter_use(r,v,action,model=model.pkg)
    // clear changes only length. Other operations can overwrite or
    // reallocate backing storage even when the array header was copied.
    if role==.Array && !t.fixed && name_of(callee)!="clear" {
        state_parameter_step(r,&v,{kind=.Element})
        state_parameter_use(r,v,.Read_Write,model=model.pkg)
    }
    return true
}
