package engine

import "core:strings"
import ast "core:odin/ast"

// A derivation retains the first observed address into this backing, including
// across a later slice/offset. Reborrowing a stale address cannot refresh it.
Borrow_Link :: struct {
    site:Cleanup_Site,
    parent,storage,local,binding:int,
    unknown,uncertain_offset,copy_only:bool,
    alternatives:[2]int, guards:[2]Cleanup_Predicate,
}
Borrow_Column :: struct { name:string, view:Cleanup_Value }

borrow_from :: proc(r:^Cleanup_Reader,n:^ast.Node,v:^Cleanup_Value,base:Cleanup_Value,storage:int,local:=0,unknown:=false) {
    idx:=r.b.index
    root:=storage
    if root==0 { root=cleanup_id(idx) }
    link:=Borrow_Link{site=cleanup_site(r,n,source_slice(r.b.catalog.entries[r.entry].file,n)),parent=base.backing_borrow,storage=root,local=local,unknown=unknown || storage==0}
    if link.parent!=0 {
        parent:=idx.backing_borrows[link.parent-1]
        link.local=parent.local; link.unknown=link.unknown || parent.unknown
    }
    append(&idx.backing_borrows,link)
    v.backing=root; v.backing_borrow=len(idx.backing_borrows)
    if v.id==0 { v.id=root }
}

borrow_storage :: proc(r:^Cleanup_Reader,v:Cleanup_Value)->int {
    if id:=cleanup_backing_id(r,v); id!=0 { return id }
    if v.is_map && !v.pointer { return container_backing(r.b.index,v.id) }
    if v.static_storage!=0 { return v.static_storage }
    return v.id
}

borrow_remaining :: proc(length,offset:Loop_Integer)->Loop_Integer {
    if length.known && offset.known && offset.value>=0 && offset.value<=length.value { return {length.value-offset.value,true} }
    return {}
}
borrow_extent :: proc(r:^Cleanup_Reader,v:Cleanup_Value)->Loop_Integer {
    if v.dynamic_array { return container_state(r,v).length }
    if v.fixed_length.known { return v.fixed_length }
    return v.extent
}
// The address of a typed element carries both its lifetime and its writable
// destination. Subslicing and element-count offsets translate the index.
borrow_array_address :: proc(r:^Cleanup_Reader,expr:^ast.Expr,base:Cleanup_Value,offset:Loop_Integer)->^Container_Address {
    address:Container_Address
    offset:=offset
    if cell:=base.container_address; cell!=nil {
        current:=r.values[cell.slot].value
        if current.is_map || container_backing(r.b.index,current.id)!=cell.storage { return nil }
        address=cell^
        offset=loop_integer_binary("+",address.key.integer,offset).integer
    } else if base.dynamic_array && expr!=nil {
        slot,_:=cleanup_lvalue(r,expr)
        if slot==0 { return nil }
        address={slot,container_backing(r.b.index,base.id),{},expr}
    } else { return nil }
    address.key={integer=offset}
    out:=new(Container_Address,r.b.work); out^=address
    return out
}
borrow_offset :: proc(r:^Cleanup_Reader,n:^ast.Node,base:Cleanup_Value,offset:Loop_Integer)->Cleanup_Value {
    out:=borrow_view(r,n,base)
    if offset.known && offset.value==0 { return out }
    out.displacement=cleanup_displace(base.displacement,offset)
    out.extent=borrow_remaining(base.extent,offset)
    if !out.extent.known || out.extent.value==0 { r.b.index.backing_borrows[out.backing_borrow-1].uncertain_offset=true }
    out.alias_slot=0; out.alias_field=nil; out.alias_targets=nil; out.container_address=borrow_array_address(r,nil,base,offset); out.element_address=nil; out.ownership_address=nil
    return out
}
borrow_view :: proc(r:^Cleanup_Reader,n:^ast.Node,v:Cleanup_Value)->Cleanup_Value {
    out:=v
    borrow_from(r,n,&out,v,borrow_storage(r,v))
    out.dynamic_array=false; out.descriptor_slot=0; out.container_slot=0
    return out
}

// A zipped SoA has a separate backing for every column. Odin projects
// view[i].field directly into that column, including through a SoA pointer.
borrow_soa_field :: proc(r:^Cleanup_Reader,site:^ast.Expr,field:^ast.Selector_Expr,address:bool)->(Cleanup_Value,bool) {
    expr:=ast.unparen_expr(field.expr)
    index,indexed:=expr.derived.(^ast.Index_Expr)
    if indexed { expr=index.expr }
    _,known:=cleanup_lvalue(r,expr)
    if !(indexed && known.soa || !indexed && known.soa_element) { return {},false }
    base:=cleanup_expr(r,expr); position:=Loop_Integer{}
    if indexed { position=cleanup_expr(r,index.index).integer }
    column:=base
    for c in base.columns { if c.name==field.field.name { column=c.view; break } }
    if address {
        view:=borrow_view(r,site,column)
        view.soa=false; view.soa_element=false; view.columns=nil; view.pointer=true
        view.extent=borrow_remaining(borrow_extent(r,column),position)
        return view,true
    }
    cleanup_backing_access(r,site,column)
    return cleanup_element(r,column,source=site,index=position),true
}

// Integer address conversions keep a base only for arithmetic derived from
// one pointer. A number cast to a pointer supplies no source-level owner.
borrow_cast :: proc(r:^Cleanup_Reader,n:^ast.Node,typ:string,v:Cleanup_Value)->Cleanup_Value {
    out:=v
    if typ=="uintptr" && (v.pointer || v.backing!=0) {
        out=borrow_view(r,n,v); out.address_integer=true; out.pointer=false
        out.container_address=nil; out.alias_slot=0; out.alias_targets=nil; out.alias_field=nil
        if v.element_type!="u8" && v.element_type!="byte" { out.extent={} }
    } else if strings.has_prefix(typ,"^") || strings.has_prefix(typ,"[^]") || typ=="rawptr" {
        if v.pointer || v.backing!=0 || v.address_integer { out=borrow_view(r,n,v) }
        else { borrow_from(r,n,&out,{},0,unknown=true) }
        out.pointer=true; out.address_integer=false
    } else if typ=="string" || strings.has_prefix(typ,"[]") {
        out=borrow_view(r,n,v); out.pointer=false
    }
    return out
}

borrow_builtin :: proc(name:string)->bool {
    switch name {
    case "raw_data","core:mem.ptr_offset","base:intrinsics.ptr_offset",
         "core:mem.slice_ptr","core:mem.byte_slice","core:mem.ptr_to_bytes","core:mem.slice_to_bytes",
         "soa_zip","soa_unzip": return true
    }
    return false
}

borrow_call :: proc(r:^Cleanup_Reader,n:^ast.Call_Expr,name:string,args,extra:[]Cleanup_Value)->Cleanup_Value {
    if len(args)==0 { return {} }
    if name=="soa_zip" {
        columns:=make([]Borrow_Column,len(args),r.b.work)
        for a,i in args {
            column:=name_of(memory_argument(n.args[i]))
            if f,ok:=n.args[i].derived.(^ast.Field_Value); ok { column=name_of(f.field) }
            columns[i]={column,borrow_view(r,n,a)}
        }
        return {id=cleanup_id(r.b.index),soa=true,columns=columns}
    }
    pos:=0
    if name=="core:mem.ptr_offset" || name=="base:intrinsics.ptr_offset" || name=="core:mem.slice_ptr" {
        pos=cleanup_argument_index(n.args,"ptr",0); if pos<0 { return {} }
    }
    if name=="core:mem.byte_slice" { pos=cleanup_argument_index(n.args,"data",0); if pos<0 { return {} } }
    base:=args[pos]
    if name=="soa_unzip" {
        if len(base.columns)>0 {
            for &result,i in extra { if i+1<len(base.columns) { result=borrow_view(r,n,base.columns[i+1].view) } }
            return borrow_view(r,n,base.columns[0].view)
        }
        view:=borrow_view(r,n,base); view.soa=false
        for &result in extra { result=view }
        return view
    }
    if name=="core:mem.ptr_offset" || name=="base:intrinsics.ptr_offset" {
        index:=cleanup_argument_index(n.args,"offset",1)
        offset:=args[index].integer if index>=0 else Loop_Integer{}
        out:=borrow_offset(r,n,base,offset); out.pointer=true; return out
    }
    if name=="raw_data" {
        if fixed:=cleanup_fixed_borrow(r,memory_argument(n.args[pos])); fixed!=0 {
            out:=base; borrow_from(r,n,&out,{},fixed,fixed); out.pointer=true
            return out
        }
    }
    out:=borrow_view(r,n,base)
    out.pointer=name=="raw_data"
    if name=="raw_data" { out.container_address=borrow_array_address(r,memory_argument(n.args[pos]),base,{0,true}) }
    if name=="core:mem.byte_slice" || name=="core:mem.ptr_to_bytes" || name=="core:mem.slice_to_bytes" {
        out.container_address=nil; out.alias_slot=0; out.alias_targets=nil; out.alias_field=nil
    }
    if name=="core:mem.slice_ptr" || name=="core:mem.byte_slice" {
        if i:=cleanup_argument_index(n.args,"len",1); i>=0 { out.extent=args[i].integer }
    }
    return out
}

cleanup_fixed_borrow :: proc(r:^Cleanup_Reader,expr:^ast.Expr)->int {
    _,base:=cleanup_lvalue(r,expr)
    if base.fixed_length.known && !base.pointer { return cleanup_stack_address(r,expr) }
    return 0
}

Borrow_Target :: struct { slot:int, field:^Cleanup_Field, guard:Cleanup_Predicate }
borrow_write_slot :: proc(r:^Cleanup_Reader,target:Borrow_Target,value:Cleanup_Value,site:Cleanup_Site) {
    idx:=r.b.index; binding:=r.values[target.slot]
    if cleanup_and(&idx.conditions,r.guard,target.guard)==GUARD_FALSE { return }
    applied:=value
    if cleanup_and(&idx.conditions,r.guard,-target.guard)!=GUARD_FALSE {
        applied=cleanup_merge(r,value,binding.value,target.guard)
    }
    binding.value=applied; binding.site=site; r.values[target.slot]=binding
    if field:=target.field; field!=nil {
        into:=cleanup_field_node(r,field.base,field.record,field.name,true,true)
        cleanup_link(idx,applied.id,into,evidence=memory_add_evidence(idx,.Field_Store,site))
        ownership_write(r,field.base,field.record,field.name,applied,site)
    }
}
borrow_join_targets :: proc(r:^Cleanup_Reader,out:^Cleanup_Value,a,b:Cleanup_Value,guards:[2]Cleanup_Predicate) {
    if a.alias_slot==b.alias_slot && raw_data(a.alias_targets)==raw_data(b.alias_targets) { return }
    targets:=make([dynamic]Borrow_Target,r.b.work)
    for v,i in ([2]Cleanup_Value{a,b}) {
        items:=v.alias_targets; single:=[1]Borrow_Target{{v.alias_slot,v.alias_field,GUARD_TRUE}}
        if v.alias_slot!=0 { items=single[:] }
        for item in items {
            item:=item
            item.guard=cleanup_and(&r.b.index.conditions,item.guard,guards[i])
            if item.guard==GUARD_FALSE { continue }
            merged:=false
            for &prior in targets { if prior.slot==item.slot {
                prior.guard=cleanup_or(&r.b.index.conditions,prior.guard,item.guard); merged=true; break
            } }
            if !merged { append(&targets,item) }
        }
    }
    out.alias_targets=targets[:]; out.alias_slot=0; out.alias_field=nil
}
borrow_join :: proc(r:^Cleanup_Reader,out:^Cleanup_Value,a,b:Cleanup_Value,guards:[2]Cleanup_Predicate) {
    borrow_join_targets(r,out,a,b,guards)
    // A branch can select two views with the same fields and different
    // columns. Join corresponding columns without merging their owners.
    if len(a.columns)>0 && raw_data(a.columns)!=raw_data(b.columns) && len(a.columns)==len(b.columns) {
        cols:=make([]Borrow_Column,len(a.columns),r.b.work)
        for first,i in a.columns {
            cols[i].name=first.name
            for second in b.columns { if first.name==second.name {
                cols[i].view=cleanup_merge(r,first.view,second.view,guards[0]); break
            } }
        }
        out.columns=cols
    }
    if a.backing_borrow==b.backing_borrow { return }
    ids:=[2]int{a.backing_borrow,b.backing_borrow}
    for v,i in ([2]Cleanup_Value{a,b}) {
        if ids[i]!=0 { continue }
        site:=Cleanup_Site{}
        if v.binding!=0 { site=r.b.index.evidence[v.binding-1].site }
        append(&r.b.index.backing_borrows,Borrow_Link{site=site,storage=borrow_storage(r,v),unknown=v.id==0})
        ids[i]=len(r.b.index.backing_borrows)
    }
    append(&r.b.index.backing_borrows,Borrow_Link{alternatives=ids,guards=guards})
    out.backing_borrow=len(r.b.index.backing_borrows)
    if out.backing==0 { out.backing=out.id }
}

Borrow_Call_Result :: struct { call,result:int }
Borrow_Input :: struct { storage,link:int }
Borrow_Return :: struct { using input:Borrow_Input, site:Cleanup_Site }
borrow_type :: proc(t:string)->bool {
    return strings.has_prefix(t,"^") || strings.has_prefix(t,"[]") || strings.has_prefix(t,"[^]") ||
           strings.has_prefix(t,"#soa[]") || t=="string" || t=="rawptr" || t=="cstring"
}
borrow_return :: proc(r:^Cleanup_Reader,result:int,v:Cleanup_Value,site:Cleanup_Site) {
    rows:=r.b.index.borrow_returns[result]
    append(&rows,Borrow_Return{{borrow_storage(r,v),v.backing_borrow},site}); r.b.index.borrow_returns[result]=rows
}
