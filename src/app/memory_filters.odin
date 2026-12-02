package main

import "core:fmt"
import "core:mem"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import gfx "../desktop"
import e "../engine"
import ui "../ui"

Memory_Group :: enum { List, Package, File, Kind, Backing, Invalidation, Use }
Memory_Level :: enum { All, Confirmed, Possible, Information }
// Whether a finding's evidence path reaches a definite end (a release, a
// reset or an inferred drop) or stops early (a limit, an opaque call, shared
// storage, an unknown order or origin).
Memory_Trace_Filter :: enum { All, Complete, Incomplete }
Memory_List_Filter :: struct { bytes:[256]u8, length:int, group:Memory_Group, level:Memory_Level, intentional_only:bool, trace:Memory_Trace_Filter }
Memory_List_Selection :: struct {
    item,site_reset,boundary,path_step:int,
    type_field,type_write:int,
    type_section:Memory_Field_Section, // one-based detail selections
    site:e.Cleanup_Site, has_site:bool, subject:e.Memory_Reset_Subject, path_choice:Memory_Path_Choice, group:string,
}
Memory_List_Place :: struct { pkg,file,search:string }
// A row can stand for several findings at one site, such as loop visits.
// item is the first; members lists all of them.
Memory_List_Row :: struct {
    borrow_groups:^[3]string,
    item:int, title,detail,search,kind:string, places:[]Memory_List_Place, level:Memory_Level, intentional:bool,
    members:[dynamic]int, rank:int, trace:Memory_Trace_Filter, stop:e.Memory_Evidence_Stop, // trace .All: not computed
}
memory_row_has :: proc(r:Memory_List_Row,item:int) -> bool {
    if r.item==item { return true }
    for m in r.members { if m==item { return true } }
    return false
}
Memory_List_Hit :: struct { row:int, group:string }
Memory_List :: struct {
    filter,applied:Memory_List_Filter,
    saved:Memory_List_Selection,
    rows:[dynamic]Memory_List_Row, hits:[dynamic]Memory_List_Hit,
    open:map[struct {mode:Memory_Group,name:string}]bool,
    ready,filtered,restore_scroll,selected_hidden,reveal:bool, count,last_item:int, scroll:i32,
    confirmed,traced:bool, // any confirmed row; evidence traces computed
}
memory_switch_list :: proc(v:^Cleanup_Review_View,section:Overview_Section) {
    if v.overview_section==section { return }
    v.lists[v.overview_section].saved=v.selection
    v.overview_section=section; v.selection=v.lists[section].saved
    v.item_scroll=true; v.lists[section].restore_scroll=true
}
memory_level_label :: proc(level:Memory_Level)->string {
    switch level {
    case .All: return "All hazards"
    case .Confirmed: return "Confirmed hazard"
    case .Possible: return "Possible hazard"
    case .Information: return "Informational note"
    }
    return ""
}
memory_finding_level :: proc(o:^e.Memory_Overview,w:e.Memory_Warning)->Memory_Level {
    if memory_warning_section(w.kind)==.Notes { return .Information }
    if w.possible || w.prior_iteration || w.backing_move { return .Possible }
    // A missing release or an escape is a lifetime concern. Neither alone
    // establishes a later invalid access or a runtime leak.
    #partial switch w.kind {
    case .No_Release,.Unreleased,.Temp_Escape: return .Possible
    case .Async_Lifetime: if o.async_lifetimes[w.async_row].state==.Overlap { return .Possible }
    case .Allocator_Mismatch:
        route:=memory_warning_route(o,w)
        if route==.Resize_Uncertain || route==.Possibly_Forgotten { return .Possible }
    }
    return .Confirmed
}
memory_finding_kind :: proc(kind:e.Memory_Warning_Kind)->string {
    switch kind {
    case .Use_After_Free: return "Use after free"
    case .Double_Free: return "Double free"
    case .Allocator_Mismatch: return "Allocator mismatch"
    case .Temp_Escape: return "Temp escape"
    case .Arena_Release: return "Ineffective release"
    case .Possible_Release: return "Conditional release"
    case .Unreleased: return "Unreleased allocation"
    case .No_Release: return "Owner without a traced release"
    case .Context_Result: return "Missing allocator parameter"
    case .Async_Lifetime: return "Asynchronous lifetime"
    case .Boundary_Cleanup: return "External ownership"
    }
    return ""
}

memory_list_place :: proc(a:^Editor,entry:int)->Memory_List_Place {
    v:=&a.cleanup_review; p:=&a.catalog.entries[entry]
    if place,ok:=v.places[p.source.file]; ok { return place }
    context.allocator=mem.dynamic_arena_allocator(&v.index_arena)
    file,relative:=e.relative_path(a.catalog.root,p.source.file)
    if !relative { file=p.source.file }
    dir:=filepath.dir(file)
    pkg:=p.package_name
    if dir!="" && dir!="." { pkg=fmt.aprintf("%s · %s",pkg,dir) }
    place:=Memory_List_Place{pkg,file,strings.to_lower(fmt.tprintf("%s %s",pkg,file))}; v.places[p.source.file]=place; return place
}
memory_list_prepare :: proc(a:^Editor,section:Overview_Section) {
    v:=&a.cleanup_review; list:=&v.lists[section]; if list.ready { return }
    context.allocator=mem.dynamic_arena_allocator(&v.index_arena)
    list.ready=true; list.open=make(type_of(list.open))
    list.rows.allocator=context.allocator; list.hits.allocator=context.allocator
    o:=&v.overview; idx:=&v.index
    add :: proc(list:^Memory_List,item:int,title,detail:string,places:[]Memory_List_Place,level:=Memory_Level.All,kind:="",more:="") {
        b:=strings.builder_make(context.temp_allocator)
        for s in ([4]string{title,detail,kind,more}) { strings.write_string(&b,s); strings.write_byte(&b,' ') }
        search:=strings.to_lower(strings.to_string(b),context.allocator)
        append(&list.rows,Memory_List_Row{item=item,title=strings.clone(title),detail=strings.clone(detail),search=search,kind=kind,places=slice.clone(places),level=level})
    }
    #partial switch section {
    case .Warnings,.Notes:
        memory_reviews_load(a)
        // One row per finding at one site: loop visits and other repeats of
        // the same statement are counted on the first.
        Merge_Key :: struct { kind:e.Memory_Warning_Kind, entry,call:int, source,related:e.Source_Location, title:string }
        merged:=make(map[Merge_Key]int,context.temp_allocator)
        for w,i in o.warnings {
            if memory_warning_section(w.kind)!=section { continue }
            title:=memory_warning_title(o,w); level:=memory_finding_level(o,w)
            key:=Merge_Key{w.kind,w.site.entry,w.ordered_call,w.site.source,w.related.source if w.has_related else {},title}
            if at,found:=merged[key]; found {
                r:=&list.rows[at]; append(&r.members,i)
                if level==.Confirmed { r.level=.Confirmed }
                continue
            }
            place:=memory_site_place(a,w.site)
            if w.ordered_call!=0 {
                caller:=idx.call_sites[w.ordered_call]; place=fmt.tprintf("%s · via %s:%d",place,a.catalog.entries[caller.entry].name,caller.source.line)
            }
            kind:=memory_finding_kind(w.kind)
            detail:=fmt.tprintf("%s · %s · %s",memory_level_label(level),kind,place)
            add(list,i,title,detail,[]Memory_List_Place{memory_list_place(a,w.site.entry)},level,kind,fmt.tprintf("%v %s",w.kind,w.site.text))
            r:=&list.rows[len(list.rows)-1]
            _,r.intentional=memory_disposition(a,i)
            r.members=make([dynamic]int); append(&r.members,i); r.rank=int(w.kind)
            merged[key]=len(list.rows)-1
        }
        for &r in list.rows {
            if r.level==.Confirmed { list.confirmed=true }
            if len(r.members)<2 { continue }
            w:=o.warnings[r.item]; site:=w.site
            item:=&a.catalog.entries[site.entry]
            place:=fmt.tprintf("%s.%s   ·   %s:%d",item.package_name,item.name,filepath.base(site.source.file),site.source.line)
            visits:=e.memory_iteration_title(idx,site)!=""
            count:=fmt.tprintf("%d loop visits",len(r.members)) if visits else fmt.tprintf("%d occurrences",len(r.members))
            r.detail=fmt.aprintf("%s · %s · %s   ·   %s",memory_level_label(r.level),r.kind,place,count)
        }
    case .Procedures:
        for p,i in o.procedures {
            entry:=&a.catalog.entries[p.entry]; place:=memory_list_place(a,p.entry)
            add(list,i,fmt.tprintf("%s.%s",entry.package_name,entry.name),fmt.tprintf("%s · %s",place.file,memory_procedure_detail(a,p)),[]Memory_List_Place{place})
        }
    case .Allocators:
        for x,i in o.allocators {
            places:=make([dynamic]Memory_List_Place,context.temp_allocator); detail:=memory_allocator_counts(x)
            if x.has_site {
                append(&places,memory_list_place(a,x.site.entry))
                detail=fmt.tprintf("%s · %s",memory_site_place(a,x.site),detail)
            } else {
                // Ambient and external domains can be used in multiple files.
                seen:=make(map[string]bool,context.temp_allocator)
                for ai in x.allocations {
                    p:=memory_list_place(a,idx.allocations[ai].site.entry)
                    if !seen[p.file] { append(&places,p); seen[p.file]=true }
                }
            }
            add(list,i,memory_allocator_title(x),detail,places[:])
        }
    case .Borrows:
        for b,i in o.borrows {
            group:=new([3]string)
            site_key :: proc(a:^Editor,site:e.Cleanup_Site)->string {
                p:=memory_list_place(a,site.entry)
                return fmt.aprintf("%s · %s · %s:%d:%d",site.text,a.catalog.entries[site.entry].name,p.file,site.source.line,site.source.column)
            }
            group[0]=site_key(a,b.owner) if b.owner.source.file!="" else "Backing unresolved"
            group[1]="Search stopped early" if b.limited else "Invalidation unresolved" if b.state==.Unknown else "No invalidation traced"
            if step,ok:=e.borrow_invalidator(b); ok { group[1]=site_key(a,step.site) }
            group[2]=site_key(a,b.use)
            conditional:=b.possible && b.state!=.Map_Slot && b.state!=.May_Move
            title:=fmt.tprintf("%s · %s%s",b.use.label,e.memory_borrow_label(b.state)," (conditional)" if conditional else "")
            add(list,i,title,memory_site_place(a,b.use),[]Memory_List_Place{memory_list_place(a,b.use.entry)},
                more=fmt.tprintf("%s %s %s",group[0],group[1],group[2]))
            list.rows[len(list.rows)-1].borrow_groups=group
        }
    case .Types:
        for record,i in idx.type_memory.records {
            entry:=&a.catalog.entries[record.entry]; place:=memory_list_place(a,record.entry)
            fields:=strings.builder_make(context.temp_allocator)
            for id in record.fields {
                f:=idx.type_memory.fields[id]; strings.write_string(&fields,f.name); strings.write_byte(&fields,' ')
            }
            add(list,i,fmt.tprintf("%s.%s",entry.package_name,entry.name),fmt.tprintf("%d fields to review · %s",len(record.fields),place.file),
                []Memory_List_Place{place},more=strings.to_string(fields))
        }
    case .Owners:
        for owner,i in o.owners {
            places:=make([dynamic]Memory_List_Place,context.temp_allocator)
            seen:=make(map[string]bool,context.temp_allocator)
            for si in owner.stores {
                p:=memory_list_place(a,idx.stores[si].site.entry)
                if !seen[p.file] { append(&places,p); seen[p.file]=true }
            }
            add(list,i,owner.label,memory_owner_detail(o,owner),places[:])
        }
    }
}
memory_list_matches :: proc(search,location:string,words:[]string)->bool {
    for word in words { if !strings.contains(search,word) && !strings.contains(location,word) { return false } }
    return true
}
memory_list_project :: proc(list:^Memory_List) {
    f:=&list.filter
    if list.filtered && list.applied==f^ { return }
    clear(&list.hits); list.count=0; list.filtered=true; list.applied=f^
    text:=strings.to_lower(string(f.bytes[:f.length]),context.temp_allocator)
    words:=strings.fields(text,context.temp_allocator)
    seen:=make(map[string]bool,context.temp_allocator)
    for &r,i in list.rows {
        if f.intentional_only && !r.intentional { continue }
        if f.level!=.All && f.level!=r.level { continue }
        if f.trace!=.All && f.trace!=r.trace { continue }
        common:=memory_list_matches(r.search,"",words)
        grouped:=f.group==.Package || f.group==.File
        matched:=common
        clear(&seen)
        for p in r.places {
            if !common && !memory_list_matches(r.search,p.search,words) { continue }
            matched=true
            if !grouped { break }
            key:=p.pkg if f.group==.Package else p.file
            if !seen[key] { append(&list.hits,Memory_List_Hit{i,key}); seen[key]=true }
        }
        if !matched { continue }
        list.count+=1
        if !grouped {
            key:=r.kind if f.group==.Kind else ""
            if r.borrow_groups!=nil && f.group>=.Backing { key=r.borrow_groups[int(f.group)-int(Memory_Group.Backing)] }
            append(&list.hits,Memory_List_Hit{i,key})
        }
        else if len(r.places)==0 { append(&list.hits,Memory_List_Hit{i,"No indexed site"}) }
    }
    if f.group==.Kind {
        // Most actionable kinds first, in the engine's order.
        context.user_ptr=list
        slice.sort_by(list.hits[:],proc(a,b:Memory_List_Hit)->bool {
            rows:=(^Memory_List)(context.user_ptr).rows
            if rows[a.row].rank!=rows[b.row].rank { return rows[a.row].rank<rows[b.row].rank }
            return a.row<b.row
        })
    } else if f.group!=.List {
        slice.sort_by(list.hits[:],proc(a,b:Memory_List_Hit)->bool {
            if a.group!=b.group { return a.group<b.group }
            return a.row<b.row
        })
    }
}
memory_list_choose :: proc(v:^Cleanup_Review_View,r:Memory_List_Row,group:string) {
    memory_overview_select(v,r.item); v.group=group
    #partial switch v.overview_section {
    case .Warnings,.Notes: v.site=v.overview.warnings[r.item].site; v.has_site=true; v.path_choice={true,{.Warning,r.item,0}}
    case .Allocators: x:=v.overview.allocators[r.item]; v.site=x.site; v.has_site=x.has_site
    case .Borrows: v.site=v.overview.borrows[r.item].use; v.has_site=true; v.path_choice={true,{.Borrow,r.item,0}}
    case .Types:
        index:=v.index.type_memory.records[r.item].entry; entry:=&v.catalog.entries[index]
        v.site={entry=index,source=entry.source,label=entry.name,text=entry.signature}; v.has_site=true
    case .Procedures:
        p:=v.overview.procedures[r.item]; entry:=&v.catalog.entries[p.entry]
        v.site={entry=p.entry,source=entry.source,text=entry.signature,label=entry.name}; v.has_site=true
    }
}

memory_list_limits :: proc(a:^Editor) {
    v:=&a.cleanup_review; o:=&v.overview
    if !o.limited && o.summarized_loops==0 && len(v.index.summarized_containers)==0 && o.async_limited==0 && o.order_limited==0 { return }
    row(&a.ui)
    if button(&a.ui,"Partial analysis · hide limits" if v.show_limits else "Partial analysis · show limits") { v.show_limits=!v.show_limits }
    if !v.show_limits { return }
    if o.summarized_loops>0 { row(&a.ui); ui.text(&a.ui,fmt.tprintf("%d loops summarized. Later iterations can have mixed outcomes.",o.summarized_loops)) }
    if n:=len(v.index.summarized_containers); n>0 { row(&a.ui); ui.text(&a.ui,fmt.tprintf("Approximate container membership in %d procedures.",n)) }
    if o.async_limited>0 { row(&a.ui); ui.text(&a.ui,fmt.tprintf("Partial lifetime evidence for %d asynchronous handoffs.",o.async_limited)) }
    if o.order_limited>0 { row(&a.ui); ui.text(&a.ui,fmt.tprintf("Partial call ordering for %d allocation instances.",o.order_limited)) }
    if o.limited { row(&a.ui); ui.text(&a.ui,"The memory analysis reached its search limit.") }
}

Memory_Filter_Choice :: enum { Grouping, Hazards, Evidence, Reset_Results }
Memory_Filter_Menu :: struct {
    anchor:ui.Rect,
    anchor_id:ui.Id,
    section:Overview_Section,
    choice:Memory_Filter_Choice,
    item:int,
    opened,seen:ui.Frame_Index,
    keyboard:bool,
}
memory_group_names := [Memory_Group]string{.List="None",.Package="Package",.File="File",.Kind="Finding kind",.Backing="Backing allocation",.Invalidation="Invalidating event",.Use="Use site"}
borrow_group_modes := [?]Memory_Group{.List,.Backing,.Invalidation,.Use}
memory_group_choice :: proc(section:Overview_Section,group:Memory_Group)->int {
    if section!=.Borrows { return int(group) }
    for mode,i in borrow_group_modes { if mode==group { return i } }
    return 0
}

memory_hazard_names := [?]string{"All hazards","Confirmed","Possible"}
memory_trace_names := [Memory_Trace_Filter]string{.All="Any trace",.Complete="Reaches its end",.Incomplete="Trace incomplete"}

memory_filter_labels :: proc(a:^Editor,section:Overview_Section,choice:Memory_Filter_Choice) -> []string {
    if choice==.Reset_Results {
        names:=[Cleanup_Section]string{.All="All",.Allocations="Allocations",.References="References",.Later_Uses="Later uses"}
        labels:=make([]string,len(names),context.temp_allocator)
        for name,kind in names {
            labels[int(kind)]=fmt.tprintf("%s (%d)",name,a.cleanup_review.counts[kind])
        }
        return labels
    }
    if choice==.Hazards { return memory_hazard_names[:] }
    if choice==.Evidence { return slice.enumerated_array(&memory_trace_names) }
    labels:=slice.enumerated_array(&memory_group_names)
    if section==.Borrows {
        names:=make([]string,len(borrow_group_modes),context.temp_allocator)
        for mode,i in borrow_group_modes { names[i]=memory_group_names[mode] }
        return names
    }
    return labels[:int(Memory_Group.Backing)] if section==.Warnings || section==.Notes else labels[:int(Memory_Group.Kind)]
}

measure_memory_filter_segments :: proc(ctx:^ui.Context,labels:[]string) -> (widths:[max(len(Memory_Group),len(Memory_Level),len(Cleanup_Section))]i32,total,longest:i32) {
    for name,i in labels {
        text_width:=max(ctx.text_width(ctx.style.font,name),ctx.text_width(ctx.style.emphasis_font,name))
        widths[i]=text_width+2*ui.SEGMENT_LABEL_INSET
        total+=widths[i]
        longest=max(longest,text_width)
    }
    return
}

memory_filter_choice :: proc(a:^Editor,section:Overview_Section,choice:Memory_Filter_Choice,selection:int) -> int {
    ctx:=&a.ui; menu:=&a.cleanup_review.filter_menu
    caption:string
    switch choice {
    case .Grouping: caption="Group by"
    case .Hazards: caption="Hazards"
    case .Evidence: caption="Evidence"
    case .Reset_Results:
    }
    labels:=memory_filter_labels(a,section,choice)
    widths,size,longest:=measure_memory_filter_segments(ctx,labels)
    target:=size
    if section==.Warnings && (choice==.Grouping || choice==.Evidence) {
        paired:=Memory_Filter_Choice.Evidence if choice==.Grouping else .Grouping
        _,paired_size,paired_longest:=measure_memory_filter_segments(ctx,memory_filter_labels(a,section,paired))
        target=max(size,paired_size)
        longest=max(longest,paired_longest)
    }
    row(ctx,26); area:=ui.layout_next(ctx)
    caption_width:i32
    if caption!="" {
        caption_width=max(ctx.text_width(ctx.style.font,"Group by"),ctx.text_width(ctx.style.font,"Hazards"),ctx.text_width(ctx.style.font,"Evidence"))+2*ctx.style.padding+ctx.style.spacing
        ui.draw_control_text(ctx,caption,{area.x,area.y,caption_width,area.h},.SECONDARY_TEXT)
    }
    available:=max(0,area.w-caption_width)
    control:=ui.Rect{area.x+caption_width,area.y,min(target,available),area.h}
    id:=ui.get_id(ctx,caption if caption!="" else "Reset results filter")
    if available>=target {
        extra:=target-size
        count:=i32(len(labels))
        for &width,i in widths[:len(labels)] {
            width+=extra/count
            if i32(i)<extra%count { width+=1 }
        }
        return ui.segmented_choice(ctx,id,control,labels,widths[:len(labels)],selection)
    }
    selected:=clamp(selection,0,len(labels)-1)
    control.w=min(control.w,longest+36)
    open:=a.popup==.MemoryFilterChoice && menu.section==section && menu.choice==choice
    if a.popup==.None &&
       (ui.button_pressed(ctx,id,control) || ctx.focus_id==id && .SPACE in ctx.key_pressed_bits) {
        a.popup=.MemoryFilterChoice
        menu^={section=section,choice=choice,item=selected,opened=ctx.frame,keyboard=true}
        open=true
    } else if open {
        ui.register_focus(ctx,id,control)
    }
    if open && ui.intersection(ui.clip(ctx),control).h>0 {
        menu.anchor=control
        menu.anchor_id=id
        menu.seen=ctx.frame
    }
    ui.draw_control_frame(ctx,id,control,.BUTTON,{.SELECTED} if open else {})
    name_area:=ui.Rect{control.x+3,control.y,max(0,control.w-23),control.h}
    display:=fit_text(labels[selected],f32(max(0,name_area.w-2*ctx.style.padding)),ui_font_size(ctx.style.font))
    ui.draw_control_text(ctx,display,name_area,.TEXT)
    ui.draw_icon(ctx,.ARROW_DOWN,{control.x+max(0,control.w-22),control.y,min(22,control.w),control.h},ctx.style.colors[.SECONDARY_TEXT])
    return selection
}

memory_filter_choice_menu :: proc(a:^Editor,w,h:i32) {
    ctx:=&a.ui; v:=&a.cleanup_review; m:=&v.filter_menu
    if m.seen!=ctx.frame || gfx.input_cancelled() {
        close_popup(a)
        return
    }
    labels:=memory_filter_labels(a,m.section,m.choice)
    check_gutter :: 16
    label_inset :: check_gutter+4*MENU_PADDING+2*MENU_LABEL_PADDING+2
    width:=m.anchor.w
    for label in labels { width=max(width,ctx.text_width(ctx.style.font,label)+label_inset) }
    height:=i32(len(labels))*MENU_ROW_HEIGHT+2*MENU_PADDING
    below:=m.anchor.y+m.anchor.h+2
    top:=below
    if below+height>h-4 && m.anchor.y>h-below { top=max(4,m.anchor.y-height-2) }
    top=clamp(top,0,max(0,h-1))
    visible_height:=min(height,max(1,h-top-4))
    if visible_height<height { width+=ctx.style.scrollbar_size }
    width=min(width,max(1,w-8))
    rect:=ui.Rect{clamp(m.anchor.x,0,max(0,w-width)),top,width,visible_height}
    fresh:=m.opened==ctx.frame
    if !fresh && (.RIGHT in ctx.mouse_pressed_bits || .MIDDLE in ctx.mouse_pressed_bits ||
                  .LEFT in ctx.mouse_pressed_bits && !ui.contains(rect,ctx.press_point)) {
        close_popup(a)
        return
    }
    if !fresh && ctx.mouse_delta!={} { m.keyboard=false }
    if !fresh && (gfx.key_pressed(.UP) || gfx.key_pressed(.DOWN)) {
        step:=1 if gfx.key_pressed(.DOWN) else -1
        m.item=(m.item+step+len(labels))%len(labels)
        m.keyboard=true
    }
    pad,spacing:=ctx.style.padding,ctx.style.spacing
    ctx.style.padding=MENU_PADDING; ctx.style.spacing=0
    defer { ctx.style.padding=pad; ctx.style.spacing=spacing }
    begin_command_list(ctx,popup_title(.MemoryFilterChoice),rect,len(labels),MENU_ROW_HEIGHT,m.item if m.keyboard else -1,fresh,w,h)
    chosen:=-1
    f:=&v.lists[m.section].filter
    selected:int
    switch m.choice {
    case .Grouping: selected=memory_group_choice(m.section,f.group)
    case .Hazards: selected=int(f.level)
    case .Evidence: selected=int(f.trace)
    case .Reset_Results: selected=int(v.section)
    }
    if !fresh && (gfx.key_pressed(.RETURN) || gfx.key_pressed(.KP_ENTER) || gfx.key_pressed(.SPACE)) { chosen=m.item }
    for label,i in labels {
        row(ctx,MENU_ROW_HEIGHT); item:=ui.layout_next(ctx)
        hovered:=ui.hot(ctx,item)
        if hovered && !m.keyboard { m.item=i }
        if m.item==i && (hovered || m.keyboard) { ui.draw_rect(ctx,item,ctx.style.colors[.BUTTON_HOVER]) }
        if i==selected { ui.draw_icon(ctx,.CHECK,{item.x+4,item.y,16,item.h},ctx.style.colors[.ACCENT]) }
        menu_draw_row(ctx,{item.x+check_gutter,item.y,max(0,item.w-check_gutter),item.h},label,"",true,false)
        if !fresh && ui.pressed_over(ctx,item) { chosen=i }
    }
    ui.end_window(ctx)
    if chosen>=0 {
        switch m.choice {
        case .Grouping: f.group=borrow_group_modes[chosen] if m.section==.Borrows else Memory_Group(chosen)
        case .Hazards: f.level=Memory_Level(chosen)
        case .Evidence: f.trace=Memory_Trace_Filter(chosen)
        case .Reset_Results: set_cleanup_section(v,Cleanup_Section(chosen))
        }
        close_popup(a)
    }
}

memory_filter_panel :: proc(a:^Editor,total:int) {
    ctx:=&a.ui; v:=&a.cleanup_review; section:=v.overview_section
    memory_list_prepare(a,section)
    list:=&v.lists[section]; f:=&list.filter
    ui.push_id(ctx,int(section)); defer ui.pop_id(ctx)
    hints:=[Overview_Section]string{.Warnings="Search warnings",.Notes="Search notes",.Allocators="Search allocators",.Owners="Search owners",.Procedures="Search procedures",.Borrows="Search backing, event or use site",.Types="Search types or fields"}
    width:=ui.get_layout(ctx).body.w
    count_width:=min(i32(110),max(48,width/4))
    clearable:=f.length>0
    clear_width:=i32(54)+ctx.style.spacing if clearable else 0
    widths:=[3]i32{max(24,width-count_width-clear_width-ctx.style.spacing),-1,0}
    if clearable { widths[1]=54; widths[2]= -1 }
    ui.layout_row(ctx,widths[:3 if clearable else 2],26)
    _=ui.textbox_raw(ctx,f.bytes[:],&f.length,ui.get_id(ctx,"Search memory rows"),ui.layout_next(ctx),hints[section],leading_icon=.SEARCH)
    if clearable && button(ctx,"Clear") { f.length=0 }
    count_rect:=ui.layout_next(ctx)
    findings:=section==.Warnings || section==.Notes
    choice:=memory_filter_choice(a,section,.Grouping,memory_group_choice(section,f.group))
    f.group=borrow_group_modes[choice] if section==.Borrows else Memory_Group(choice)
    if section==.Warnings {
        // Confidence only helps when some findings are confirmed.
        if list.confirmed || f.level!=.All { f.level=Memory_Level(memory_filter_choice(a,section,.Hazards,int(f.level))) }
        else { row(ctx,20); ui.caption(ctx,"Every finding here is a possible hazard. Filter by how far its evidence reaches.") }
        f.trace=Memory_Trace_Filter(memory_filter_choice(a,section,.Evidence,int(f.trace)))
        if f.trace!=.All { memory_list_traces(a,list) }
    }
    if findings && (len(v.reviews.records)>0 || f.intentional_only) {
        row(ctx); _=ui.checkbox(ctx,"Intentional only",&f.intentional_only)
    }
    changed:=!list.filtered || f^!=list.applied
    memory_list_project(list)
    ui.draw_control_text(ctx,fmt.tprintf("%d / %d",list.count,total),count_rect,.SECONDARY_TEXT,{.ALIGN_CENTER})
    if changed && !list.restore_scroll { list.scroll=0; list.restore_scroll=true; list.reveal=true }
    container:=ui.get_container(ctx,"Filtered memory rows")
    if changed || list.last_item!=v.item || list.reveal {
        selected:=-1
        for h,i in list.hits {
            if !memory_row_has(list.rows[h.row],v.item) { continue }
            if selected<0 { selected=i }
            if h.group==v.group { selected=i; break }
        }
        list.selected_hidden=v.item>=0 && selected<0
        list.last_item=v.item
        if selected>=0 && list.reveal {
            v.group=list.hits[selected].group
            if v.group!="" { list.open[{f.group,v.group}]=true }
            memory_list_reveal(list,selected,container,ctx.style.spacing,ctx.style.padding)
        }
        list.reveal=false
    }
    if list.restore_scroll { container.scroll.y=list.scroll; list.restore_scroll=false }
    if list.selected_hidden {
        row(ctx)
        if button(ctx,"Show selected row outside filter") {
            f.length=0; f.level=.All; f.trace=.All; f.intentional_only=false; list.reveal=true; list.restore_scroll=true; list.filtered=false
        }
    }
    row(ctx,-1); ui.begin_panel(ctx,"Filtered memory rows"); defer ui.end_panel(ctx)
    list.scroll=container.scroll.y
    if list.count==0 { row(ctx); ui.text(ctx,"No matching rows." if total>0 else "No rows in this section."); return }
    for i:=0;i<len(list.hits); {
        first:=list.hits[i]; end:=i+1
        if f.group!=.List {
            for end<len(list.hits) && list.hits[end].group==first.group { end+=1 }
            key:=struct {mode:Memory_Group,name:string}{f.group,first.group}; expanded:=list.open[key]
            row(ctx,24)
            if button(ctx,fmt.tprintf("%s %s (%d)","−" if expanded else "+",first.group,end-i)) { expanded=!expanded; list.open[key]=expanded }
            if !expanded { i=end; continue }
        }
        ui.push_id(ctx,first.group)
        for h in list.hits[i:end] {
            r:=list.rows[h.row]
            detail:=r.detail
            if o:=v.tracking.overlay; findings && o!=nil {
                groups:=o.by_site[tracking_warning_source(v,v.overview.warnings[r.item])]
                if len(groups)>0 { detail=fmt.tprintf("Run at site ×%d · %s",tracking_count(o,groups[:]),detail) }
            }
            switch r.trace {
            case .All:
            case .Complete: detail=fmt.tprintf("Reaches its end · %s",detail)
            case .Incomplete: detail=fmt.tprintf("Trace incomplete: %s · %s",strings.to_lower(memory_stop_title(r.stop),context.temp_allocator),detail)
            }
            if r.intentional { detail=fmt.tprintf("Intentional · %s",detail) }
            if memory_overview_row(a,r.title,detail,r.item,memory_row_has(r,v.item)) { memory_list_choose(v,r,h.group); list.selected_hidden=false }
        }
        ui.pop_id(ctx); i=end
    }
}


// The evidence path of each row's first finding decides whether it reaches a
// definite end. Paths are computed once, on first use of the filter.
memory_list_traces :: proc(a:^Editor,list:^Memory_List) {
    if list.traced { return }
    list.traced=true; v:=&a.cleanup_review
    for &r in list.rows {
        path:=memory_selected_path(v,{true,{.Warning,r.item,0}})
        r.stop=path.stop
        #partial switch path.stop {
        case .Complete,.No_Release_Observed,.Allocator_Managed: r.trace=.Complete
        case: r.trace=.Incomplete
        }
    }
    list.filtered=false
}

// The panel normally clamps scroll to the preceding frame's content height.
// A filter or a collapsed group can change that height by hundreds of rows.
memory_list_reveal :: proc(list:^Memory_List,at:int,container:^ui.Container,spacing,padding:i32) {
    y,selected_y:=i32(0),i32(0)
    group:=""; expanded:=true
    for h,i in list.hits {
        if list.filter.group!=.List && (i==0 || h.group!=group) {
            group=h.group; expanded=list.open[{list.filter.group,group}]
            y+=24+spacing
        }
        if i==at { selected_y=y }
        if expanded { y+=40+spacing }
    }
    container.content_size.y=max(0,y-spacing)
    if selected_y<list.scroll || selected_y+40+2*padding>list.scroll+container.body.h {
        list.scroll=max(0,selected_y-24-spacing)
    }
}
