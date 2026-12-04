package main

import "core:fmt"
import "core:mem"
import "core:strings"
import e "../engine"
import ui "../ui"

Memory_Field_Section :: enum { Writes, Cleanup, Ownership }

memory_field_part :: proc(part:e.Memory_Field_Part)->string {
    switch part {
    case .Field: return "Field"
    case .Backing: return "Backing storage"
    case .Element: return "Array element"
    case .Key: return "Map key"
    case .Value: return "Map value"
    }
    return ""
}

memory_type_site :: proc(a:^Editor,site:e.Cleanup_Site,title:string,id:int,choice:=Memory_Path_Choice{},step:= -1)->bool {
    v:=&a.cleanup_review; presented:=site
    condition:=e.memory_field_guard(&v.index,a.catalog,site)
    presented.label=fmt.tprintf("%s · if %s",title,condition) if condition!="" else title
    if !cleanup_evidence_row(a,presented,id,v.has_site && v.site==site && v.path_choice==choice && (step<0 || step==v.path_step)) { return false }
    v.has_site=true; v.site=site; v.path_choice=choice; v.path_step=step; v.site_reset= -1; v.subject={}
    return true
}

memory_field_write_title :: proc(w:e.Memory_Field_Write)->string {
    kind:=memory_field_part(w.part)
    if w.conditional_member { kind=fmt.tprintf("%s · conditional membership",kind) }
    if w.cleared { return fmt.tprintf("%s · cleared to nil · %s",kind,w.site.label) }
    if w.static_storage!=0 { return fmt.tprintf("%s · borrowed static storage · %s",kind,w.site.label) }
    if w.borrow!=0 { return fmt.tprintf("%s · borrowed view · %s",kind,w.site.label) }
    if w.fresh { return fmt.tprintf("%s · fresh allocation · %s",kind,w.site.label) }
    return fmt.tprintf("%s · assigned value · %s",kind,w.site.label)
}

memory_field_write_row :: proc(a:^Editor,wi:int,prefix:string) {
    v:=&a.cleanup_review; w:=v.index.type_memory.writes[wi]
    title:=memory_field_write_title(w)
    if prefix!="" { title=fmt.tprintf("%s · %s",prefix,title) }
    if memory_type_site(a,w.site,title,wi,{true,{.Field_Write,wi,0}}) { v.type_write=wi+1; v.item_scroll=true }
}

memory_type_write_outcomes :: proc(a:^Editor,wi:int) {
    ctx:=&a.ui; v:=&a.cleanup_review; idx:=&v.index
    w:=idx.type_memory.writes[wi]
    path:=memory_selected_path(v,{true,{.Field_Write,wi,0}})
    row(ctx); ui.heading(ctx,fmt.tprintf("Selected write · %s",w.site.label))
    if w.cleared { row(ctx); ui.text(ctx,"This write clears the field."); return }
    if idx.type_memory.fields[w.field].shape==.Embedded {
        if len(w.children)==0 { row(ctx); ui.text(ctx,"The nested values at this write are unresolved.") }
        else {
            row(ctx); ui.heading(ctx,"Nested writes in this initializer")
            ui.push_id(ctx,"initializer members"); defer ui.pop_id(ctx)
            for member in w.children { memory_field_write_row(a,member.write,member.path) }
        }
        return
    }
    if path.allocator>=0 {
        row(ctx); ui.text(ctx,fmt.tprintf("Allocator on this path · %s",e.memory_allocator_display(v.overview.allocators[path.allocator])))
    }
    if w.partial_contents { row(ctx); ui.text(ctx,"Additional container members could not be identified.") }
    if path.stop==.Unknown_Origin || path.stop==.Shared_Storage || path.stop==.Search_Limit {
        row(ctx); ui.text(ctx,memory_path_end(path.stop))
    }
    origins :: bit_set[e.Memory_Evidence_Kind]{.Allocation,.Allocator,.Backing_Borrow,.Static_Storage,.Local_Storage,.Condition,.Argument}
    for s,j in path.steps {
        if s.kind not_in origins && !(s.kind==.Container_Store && w.insertion.source.file!="") { continue }
        _=memory_type_site(a,s.site,fmt.tprintf("%s · %s",memory_step_name(s.kind),s.site.text),2000000+j,{true,path.selection},j)
    }
    if w.borrow!=0 || w.static_storage!=0 { return }
    alternatives,ok:=v.field_alternatives[wi]
    if !ok {
        context.allocator=mem.dynamic_arena_allocator(&v.index_arena)
        alternatives=e.memory_field_alternatives(&v.lookup,wi)
        v.field_alternatives[wi]=alternatives
    }
    if len(alternatives.rows)>0 { row(ctx); ui.heading(ctx,"Allocation outcomes for this write") }
    else { row(ctx); ui.text(ctx,"Ownership and subsequent cleanup are unresolved for this write.") }
    if alternatives.limited { row(ctx); ui.text(ctx,"Additional allocation paths may exist beyond the search limit.") }
    for item,j in alternatives.rows {
        x:=v.overview.allocations[item.selection.index].outcomes[item.selection.outcome]
        evidence:=memory_selected_path(v,{true,item.selection})
        if item.step<0 || item.step>=len(evidence.steps) { continue }
        s:=evidence.steps[item.step]
        allocator:="unresolved allocator"
        if x.allocator>=0 { allocator=e.memory_allocator_display(v.overview.allocators[x.allocator]) }
        label:=fmt.tprintf("%s · %s",memory_fate_title(x.fate),allocator)
        if x.lifetime.state!=.None { label=fmt.tprintf("%s · %s",label,e.memory_lifetime_label(x.lifetime.state)) }
        if evidence.possible { label=fmt.tprintf("Possible · %s",label) }
        if x.call!=0 {
            caller:=idx.call_sites[x.call]
            label=fmt.tprintf("%s · %s:%d",label,a.catalog.entries[caller.entry].name,caller.source.line)
        }
        _=memory_type_site(a,s.site,label,3000000+j,{true,item.selection},item.step)
        ui.push_id(ctx,j); defer ui.pop_id(ctx)
        details :: bit_set[e.Memory_Evidence_Kind]{.Allocator,.Argument,.Release,.Release_Attempt,.Reset,.Opaque_Call,.Drop,.Condition}
        for step,k in evidence.steps {
            if step.kind not_in details { continue }
            _=memory_type_site(a,step.site,fmt.tprintf("%s · %s",memory_step_name(step.kind),step.site.text),4000000+k,{true,item.selection},k)
        }
    }
}

memory_field_summary :: proc(idx:^e.Cleanup_Index,f:^e.Memory_Type_Field)->string {
    owned,borrowed,conditional,open,fresh:=false,false,false,false,false
    claims:=idx.ownership_by_slot[f.slot]
    for i in claims {
        status:=idx.ownership[i].state
        owned=owned || status==.Owned; borrowed=borrowed || status==.Borrowed
        conditional=conditional || status==.Conditional
    }
    for i in f.writes {
        w:=idx.type_memory.writes[i]
        fresh=fresh || w.fresh
        borrowed=borrowed || w.borrow!=0 || w.static_storage!=0
        conditional=conditional || w.site.guard!=e.GUARD_TRUE
        open=open || !w.fresh && w.borrow==0 && w.static_storage==0 && !w.cleared
    }
    parts:=make([dynamic]string,context.temp_allocator)
    if owned { append(&parts,"owned on observed paths") }
    if fresh { append(&parts,"allocated storage") }
    if borrowed { append(&parts,"borrowed on observed paths") }
    if conditional { append(&parts,"conditional") }
    if f.shape==.Opaque { append(&parts,"external layout unresolved") }
    if f.shape==.Embedded { append(&parts,"embedded record") }
    if open || len(parts)==0 { append(&parts,"ownership unresolved") }
    return strings.join(parts[:]," / ",context.temp_allocator)
}

memory_type_details :: proc(a:^Editor) {
    ctx:=&a.ui; v:=&a.cleanup_review; idx:=&v.index; t:=&idx.type_memory
    if v.item<0 || v.item>=len(t.records) { return }
    record:=t.records[v.item]; entry:=&a.catalog.entries[record.entry]
    row(ctx); ui.heading(ctx,fmt.tprintf("%s.%s",entry.package_name,entry.name))
    if v.type_field==0 {
        for fi in record.fields {
            f:=t.fields[fi]
            if memory_type_site(a,f.site,fmt.tprintf("%s · %s · %s",f.name,f.typ,memory_field_summary(idx,&t.fields[fi])),fi) { v.type_field=fi+1; v.type_write=0; v.type_section=.Writes; v.item_scroll=true }
        }
        return
    }
    field:=&t.fields[v.type_field-1]
    row(ctx); if button(ctx,"All fields") { v.type_field=0; v.type_write=0; v.item_scroll=true; return }
    _=memory_type_site(a,field.site,fmt.tprintf("%s · %s",field.name,field.typ),-1)
    if field.shape==.Map { row(ctx); ui.text(ctx,"Map keys, values and backing storage have separate lifetimes.") }
    if field.shape==.Array { row(ctx); ui.text(ctx,"Array elements and backing storage have separate lifetimes.") }
    for key,i in ([3]string{field.nested,field.key_record,field.element_record}) {
        if child:=t.record_by_key[key]; child>0 && len(t.records[child-1].fields)>0 {
            name:=a.catalog.entries[t.records[child-1].entry].name
            label:=fmt.tprintf("Inspect %s fields across all instances",name) if i==0 else
                  fmt.tprintf("Inspect %s type · %s", "key" if i==1 else "element",name)
            if i==0 && field.shape==.Pointee { label=fmt.tprintf("Inspect pointed-to type · %s",name) }
            row(ctx); if button(ctx,label) {
                memory_list_choose(v,Memory_List_Row{item=child-1},""); v.lists[.Types].reveal=true; v.lists[.Types].restore_scroll=true; return
            }
        }
    }
    counts:=[Memory_Field_Section]int{.Writes=len(field.writes)+len(field.nested_writes),.Cleanup=len(field.releases),.Ownership=len(idx.ownership_by_slot[field.slot])}
    columns(ctx,3,24)
    for group in Memory_Field_Section {
        if ui.tab_button(ctx,fmt.tprintf("%v (%d)",group,counts[group]),v.type_section==group) { v.type_section=group }
    }
    if v.type_section==.Ownership {
        if counts[.Ownership]>0 { memory_ownership_group(a,slot=field.slot) }
        else { row(ctx); ui.text(ctx,"No relationship between a record flag and cleanup was traced.") }
        return
    }
    if v.type_section==.Writes {
        if v.type_write>0 { memory_type_write_outcomes(a,v.type_write-1) }
        if len(field.writes)+len(field.nested_writes)>0 { row(ctx); ui.heading(ctx,"Initializers and writes across instances") }
        for wi in field.writes { memory_field_write_row(a,wi,"") }
        for nested in field.nested_writes { memory_field_write_row(a,nested.write,nested.path) }
        if counts[.Writes]==0 { row(ctx); ui.text(ctx,"No source write was identified for this field.") }
        return
    }
    if len(field.releases)>0 { row(ctx); ui.heading(ctx,"Cleanup operations on this field") }
    for ri in field.releases {
        release:=idx.releases[ri]; effect:=v.overview.release_effects[ri]
        title:=fmt.tprintf("%v · %s",effect,release.site.text)
        site:=release.site; site.guard=release.guard
        _=memory_type_site(a,site,title,5000000+ri,{true,{.Field_Release,ri,0}})
    }
    if len(field.releases)==0 {
        row(ctx); ui.text(ctx,"No direct field cleanup traced. Individual writes can have their own release or reset.")
    }
}
