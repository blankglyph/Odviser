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
// One distinct source-level path among a row's findings. item is its first
// finding; members are the findings whose visible evidence is the same.
Memory_Row_Path :: struct { item:int, members:[]int, title,detail:string }
// A row can stand for several findings at one statement, such as loop visits
// or the same access reached through different callers. item is the first;
// members lists all of them. paths is empty unless they differ visibly.
Memory_List_Row :: struct {
    borrow_groups:^[3]string,
    item:int, title,detail,search,kind:string, places:[]Memory_List_Place, level:Memory_Level, intentional:bool,
    members:[dynamic]int, rank:int, trace:Memory_Trace_Filter, stop:e.Memory_Evidence_Stop, // trace .All: not computed
    paths:[]Memory_Row_Path,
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
    matched:int, // findings on the matching rows; a row can hold several
    view_height:i32, // visible list height last frame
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
    context.allocator=memory_scope_allocator(v)
    projection:=&v.scope.projection; scoped:=projection.reach.scope.kind!=.Project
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
        // One row per finding at one statement. Loop visits, accesses in
        // another column of the line and paths through different callers
        // share it. The details offer each distinct path.
        Merge_Key :: struct { kind:e.Memory_Warning_Kind, entry,line:int, file:string, related:e.Source_Location, title:string }
        merged:=make(map[Merge_Key]int,context.temp_allocator)
        for w,i in o.warnings {
            if memory_warning_section(w.kind)!=section { continue }
            title:=memory_warning_title(o,w); level:=memory_finding_level(o,w)
            key:=Merge_Key{w.kind,w.site.entry,w.site.source.line,w.site.source.file,w.related.source if w.has_related else {},title}
            if at,found:=merged[key]; found {
                r:=&list.rows[at]; append(&r.members,i)
                if level==.Confirmed { r.level=.Confirmed }
                continue
            }
            place:=memory_site_place(a,w.site)
            if via:=memory_warning_via(a,w); via!="" { place=fmt.tprintf("%s · %s",place,via) }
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
            // Name the caller when every path goes through the same one.
            via:=memory_warning_via(a,w)
            for m in r.members { if memory_warning_via(a,o.warnings[m])!=via { via=""; break } }
            if via!="" { place=fmt.tprintf("%s · %s",place,via) }
            memory_row_paths(a,&r)
            count:=fmt.tprintf("%d paths",len(r.paths))
            if len(r.paths)==0 {
                visits:=e.memory_iteration_title(idx,site)!=""
                count=fmt.tprintf("%d loop visits",len(r.members)) if visits else fmt.tprintf("%d occurrences",len(r.members))
            }
            r.detail=fmt.aprintf("%s · %s · %s   ·   %s",memory_level_label(r.level),r.kind,place,count)
            // A caller or column named only on a path is still searchable.
            for p in r.paths { r.search=strings.to_lower(fmt.tprintf("%s %s %s",r.search,p.title,p.detail)) }
        }
        memory_rows_distinct(a,list)
    case .Procedures:
        for p,i in o.procedures {
            entry:=&a.catalog.entries[p.entry]; place:=memory_list_place(a,p.entry)
            add(list,i,fmt.tprintf("%s.%s",entry.package_name,entry.name),fmt.tprintf("%s · %s",place.file,memory_procedure_detail(a,p)),[]Memory_List_Place{place})
        }
    case .Allocators:
        for x,i in o.allocators {
            if scoped && !projection.visible_allocators[i] { continue }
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
            if scoped && !projection.visible_borrows[i] { continue }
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
            if scoped && len(record.fields)==0 { continue }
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
            if scoped && len(owner.stores)==0 { continue }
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
// The call through which an ordered finding's path reaches its statement.
memory_warning_via :: proc(a:^Editor,w:e.Memory_Warning)->string {
    if w.ordered_call==0 { return "" }
    caller:=a.cleanup_review.index.call_sites[w.ordered_call]
    return fmt.tprintf("via %s:%d",a.catalog.entries[caller.entry].name,caller.source.line)
}
// Findings that read the same in the source share a path: loop visits,
// analysis instances and call records can differ without any visible
// difference in the code.
memory_warning_path_key :: proc(a:^Editor,w:e.Memory_Warning)->string {
    b:=strings.builder_make(context.temp_allocator)
    fmt.sbprintf(&b,"%v|%s|",w.site.source,memory_warning_via(a,w))
    for s in w.ordered_steps { fmt.sbprintf(&b,"%v@%v;",s.kind,s.site.source) }
    return strings.to_string(b)
}
// Label each distinct path of a merged row by what sets it apart: the column
// of the access, the calls between the steps every path shares, and the
// caller. Loop visits of one path stay together and are counted.
memory_row_paths :: proc(a:^Editor,r:^Memory_List_Row) {
    v:=&a.cleanup_review; o:=&v.overview; idx:=&v.index
    groups:=make([dynamic][dynamic]int,context.temp_allocator)
    by_key:=make(map[string]int,context.temp_allocator)
    for m in r.members {
        key:=memory_warning_path_key(a,o.warnings[m])
        if at,ok:=by_key[key]; ok { append(&groups[at],m); continue }
        by_key[key]=len(groups)
        g:=make([dynamic]int,context.temp_allocator); append(&g,m); append(&groups,g)
    }
    if len(groups)<2 { return }
    first:=o.warnings[groups[0][0]]
    columns,callers:=false,false
    for g in groups[1:] {
        w:=o.warnings[g[0]]
        columns=columns || w.site.source.column!=first.site.source.column
        callers=callers || memory_warning_via(a,w)!=memory_warning_via(a,first)
    }
    // Each path as the places it passes, without the finding's own statement,
    // which the row already names.
    chains:=make([][dynamic]string,len(groups),context.temp_allocator)
    for g,i in groups {
        w:=o.warnings[g[0]]
        chains[i].allocator=context.temp_allocator
        for s in w.ordered_steps {
            if s.site.source.file==w.site.source.file && s.site.source.line==w.site.source.line { continue }
            name:=fmt.tprintf("%s:%d",a.catalog.entries[s.site.entry].name,s.site.source.line)
            if len(chains[i])==0 || chains[i][len(chains[i])-1]!=name { append(&chains[i],name) }
        }
    }
    // Places every path passes at its start or end do not tell them apart.
    shortest:=len(chains[0])
    for c in chains[1:] { shortest=min(shortest,len(c)) }
    prefix,suffix:=0,0
    prefix_loop: for prefix<shortest {
        for c in chains[1:] { if c[prefix]!=chains[0][prefix] { break prefix_loop } }
        prefix+=1
    }
    suffix_loop: for prefix+suffix<shortest {
        for c in chains[1:] { if c[len(c)-1-suffix]!=chains[0][len(chains[0])-1-suffix] { break suffix_loop } }
        suffix+=1
    }
    // Paths usually part ways near the finding. Name the calls closest to it,
    // as few as tell every path apart.
    longest:=0
    for c in chains { longest=max(longest,len(c)-prefix-suffix) }
    shown:=min(longest,MEMORY_PATH_CALLS)
    tails: for count in 1..<shown {
        seen:=make(map[string]bool,context.temp_allocator)
        for c,i in chains {
            middle:=c[prefix:len(c)-suffix]
            w:=o.warnings[groups[i][0]]
            key:=fmt.tprintf("%d|%s|%s",w.site.source.column,memory_warning_via(a,w),strings.join(middle[max(0,len(middle)-count):]," ",context.temp_allocator))
            if key in seen { continue tails }
            seen[key]=true
        }
        shown=count; break
    }
    paths:=make([]Memory_Row_Path,len(groups))
    labels:=make(map[string]bool,context.temp_allocator)
    for g,i in groups {
        w:=o.warnings[g[0]]
        title:=strings.builder_make(context.temp_allocator)
        if columns { memory_detail_part(&title,fmt.tprintf("Column %d",w.site.source.column)) }
        if middle:=chains[i][prefix:len(chains[i])-suffix]; len(middle)>0 {
            cut:=max(0,len(middle)-shown)
            chain:=strings.join(middle[cut:]," → ",context.temp_allocator)
            memory_detail_part(&title,fmt.tprintf("Through %s%s%s","… → " if prefix+cut>0 else "",chain," → …" if suffix>0 else ""))
        }
        if strings.builder_len(title)==0 { fmt.sbprintf(&title,"Path %d",i+1) }
        detail:=strings.builder_make(context.temp_allocator)
        if len(w.ordered_steps)>0 { memory_detail_part(&detail,memory_count(len(w.ordered_steps),"step","steps")) }
        if callers { if via:=memory_warning_via(a,w); via!="" { memory_detail_part(&detail,via) } }
        visits:=make(map[string]bool,context.temp_allocator)
        for m in g { if visit:=e.memory_iteration_title(idx,o.warnings[m].site); visit!="" { visits[visit]=true } }
        if len(visits)>1 { memory_detail_part(&detail,fmt.tprintf("%d loop visits",len(visits))) }
        if len(g)>max(1,len(visits)) { memory_detail_part(&detail,fmt.tprintf("%d analyzed instances",len(g))) }
        label:=strings.to_string(title); text:=strings.to_string(detail)
        if fmt.tprintf("%s\x00%s",label,text) in labels { memory_detail_part(&detail,fmt.tprintf("path %d",i+1)); text=strings.to_string(detail) }
        labels[fmt.tprintf("%s\x00%s",label,text)]=true
        paths[i]={item=g[0],members=slice.clone(g[:]),title=strings.clone(label),detail=strings.clone(text)}
    }
    r.paths=paths
}
// Rows with one title at one statement differ in their related site, such as
// which release the access follows. Name it. Rows that still read the same
// sit in different files or declarations. Name those too.
memory_rows_distinct :: proc(a:^Editor,list:^Memory_List) {
    o:=&a.cleanup_review.overview
    groups:=make(map[string][dynamic]int,context.temp_allocator)
    for r,i in list.rows {
        w:=o.warnings[r.item]
        key:=fmt.tprintf("%s\x00%d\x00%s\x00%d",r.title,w.site.entry,w.site.source.file,w.site.source.line)
        rows:=groups[key]; rows.allocator=context.temp_allocator; append(&rows,i); groups[key]=rows
    }
    for _,rows in groups {
        if len(rows)<2 { continue }
        hints:=make([]string,len(rows),context.temp_allocator)
        for i,n in rows {
            w:=o.warnings[list.rows[i].item]
            if !w.has_related { continue }
            verb:="released at" if w.kind==.Use_After_Free || w.kind==.Double_Free else "related site"
            hints[n]=fmt.tprintf("%s %s:%d",verb,a.catalog.entries[w.related.entry].name,w.related.source.line)
        }
        // Two related sites on one line differ in their column.
        for i,n in rows {
            w:=o.warnings[list.rows[i].item]
            for m in 0..<len(rows) { if m!=n && hints[m]==hints[n] && hints[n]!="" { hints[n]=fmt.tprintf("%s:%d",hints[n],w.related.source.column); break } }
        }
        for i,n in rows { if hints[n]!="" { r:=&list.rows[i]; r.detail=fmt.aprintf("%s   ·   %s",r.detail,hints[n]) } }
    }
    shown:=make(map[string][dynamic]int,context.temp_allocator)
    for r,i in list.rows {
        text:=fmt.tprintf("%s\x00%s",r.title,r.detail)
        rows:=shown[text]; rows.allocator=context.temp_allocator; append(&rows,i); shown[text]=rows
    }
    for _,rows in shown {
        if len(rows)<2 { continue }
        files:=make(map[string]bool,context.temp_allocator)
        for i in rows { files[memory_list_place(a,o.warnings[list.rows[i].item].site.entry).file]=true }
        for i,n in rows {
            r:=&list.rows[i]
            hint:=memory_list_place(a,o.warnings[r.item].site.entry).file if len(files)==len(rows) else fmt.tprintf("finding %d of %d",n+1,len(rows))
            r.detail=fmt.aprintf("%s   ·   %s",r.detail,hint)
        }
    }
}
// A row that merges several paths to one finding offers each of them in its
// details. Choosing one shows its own lifecycle and review. Long lists show
// the first few and the chosen path until the user asks for all of them.
MEMORY_PATH_ROW_LIMIT :: 12
MEMORY_PATH_CALLS :: 5 // most calls a path label names
memory_warning_paths :: proc(a:^Editor) {
    ctx:=&a.ui; v:=&a.cleanup_review; list:=&v.lists[v.overview_section]
    for r in list.rows {
        if !memory_row_has(r,v.item) { continue }
        if len(r.paths)<2 { return }
        row(ctx,25); ui.heading(ctx,fmt.tprintf("Paths (%d)",len(r.paths)))
        for p,i in r.paths {
            selected:=slice.contains(p.members,v.item)
            if !v.warning_paths_all && i>=MEMORY_PATH_ROW_LIMIT && !selected { continue }
            detail:=p.detail
            if _,ok:=memory_disposition(a,p.item); ok { detail=fmt.tprintf("Intentional · %s",detail) }
            if memory_overview_row(a,p.title,detail,7300000+i,selected) && !selected {
                group:=v.group; memory_overview_select(v,p.item); v.group=group
                v.site=v.overview.warnings[p.item].site; v.has_site=true; v.path_choice={true,{.Warning,p.item,0}}
            }
        }
        if len(r.paths)>MEMORY_PATH_ROW_LIMIT {
            row(ctx)
            label:=fmt.tprintf("Show all %d paths",len(r.paths)) if !v.warning_paths_all else "Show fewer paths"
            if button(ctx,label) { v.warning_paths_all=!v.warning_paths_all }
        }
        return
    }
}
memory_list_matches :: proc(search,location:string,words:[]string)->bool {
    for word in words { if !strings.contains(search,word) && !strings.contains(location,word) { return false } }
    return true
}
memory_list_project :: proc(list:^Memory_List) {
    f:=&list.filter
    if list.filtered && list.applied==f^ { return }
    clear(&list.hits); list.count=0; list.matched=0; list.filtered=true; list.applied=f^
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
        list.count+=1; list.matched+=max(1,len(r.members))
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

// Review navigation owns the selection and scroll request. The list keeps
// its filters even when the exact finding is outside the current results.
memory_inspect_finding :: proc(v:^Cleanup_Review_View,i:int) {
    memory_switch_list(v,memory_warning_section(v.overview.warnings[i].kind))
    memory_list_choose(v,Memory_List_Row{item=i},"")
    list:=&v.lists[v.overview_section]
    list.restore_scroll=true; list.reveal=true
    v.reviews.panel=false
}

memory_container_count :: proc(v:^Cleanup_Review_View)->int {
    if v.scope.projection.reach.scope.kind==.Project { return len(v.index.summarized_containers) }
    return v.scope.projection.summarized_containers
}

memory_has_limits :: proc(v:^Cleanup_Review_View)->bool {
    o:=&v.overview
    return memory_partial_outcome(v,-1) || o.summarized_loops>0 || memory_container_count(v)>0 || o.async_limited>0 || o.order_limited>0 || o.borrow_limited>0 || o.ownership_limited>0
}

memory_list_limits :: proc(a:^Editor) {
    v:=&a.cleanup_review; o:=&v.overview
    if !memory_has_limits(v) { return }
    row(&a.ui)
    if button(&a.ui,"Partial analysis · hide limits" if v.show_limits else "Partial analysis · show limits") { v.show_limits=!v.show_limits; a.persistence.workspace_dirty=true }
    if !v.show_limits { return }
    if o.interrupted { row(&a.ui); ui.text(&a.ui,"Analysis interrupted. Results are incomplete.") }
    if v.scope.projection.incomplete { row(&a.ui); ui.text(&a.ui,"Incomplete scope. Some caller paths could not be checked.") }
    if o.summarized_loops>0 { row(&a.ui); ui.text(&a.ui,fmt.tprintf("%d loops summarized. Later iterations can have mixed outcomes.",o.summarized_loops)) }
    if n:=memory_container_count(v); n>0 { row(&a.ui); ui.text(&a.ui,fmt.tprintf("Approximate container membership in %d procedures.",n)) }
    if o.async_limited>0 { row(&a.ui); ui.text(&a.ui,fmt.tprintf("Partial lifetime evidence for %d asynchronous handoffs.",o.async_limited)) }
    if o.order_limited>0 { row(&a.ui); ui.text(&a.ui,fmt.tprintf("Partial call ordering for %d allocation instances.",o.order_limited)) }
    if o.borrow_limited>0 { row(&a.ui); ui.text(&a.ui,fmt.tprintf("Partial borrow evidence for %d queries.",o.borrow_limited)) }
    if o.ownership_limited>0 { row(&a.ui); ui.text(&a.ui,fmt.tprintf("Partial ownership evidence for %d observations.",o.ownership_limited)) }
    if v.index.points_limited { row(&a.ui); ui.text(&a.ui,"Receiver or context discovery reached its limit. Some call targets and fields remain uncertain.") }
    if v.index.allocator_limited { row(&a.ui); ui.text(&a.ui,"Allocator resolution is incomplete. Some backing relationships remain uncertain.") }
    if v.index.reset_flow_limited { row(&a.ui); ui.text(&a.ui,"Reset discovery is incomplete. Additional affected allocations may exist.") }
    if v.index.conditions.limited { row(&a.ui); ui.text(&a.ui,"Condition analysis reached its limit. Some paths remain uncertain.") }
    if v.index.return_limited { row(&a.ui); ui.text(&a.ui,"Returned value tracing reached its search limit.") }
    if v.index.handoff_limited { row(&a.ui); ui.text(&a.ui,"Handoff tracing reached its search limit.") }
    if v.index.type_limited { row(&a.ui); ui.text(&a.ui,"Type resolution reached its depth limit.") }
    if o.limited && !o.interrupted { row(&a.ui); ui.text(&a.ui,"The memory analysis reached a search limit.") }
}

Memory_Filter_Choice :: enum { Grouping, Hazards, Evidence, Reset_Results, Section }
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
    if choice==.Section { return memory_section_labels(&a.cleanup_review) }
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

measure_memory_filter_segments :: proc(ctx:^ui.Context,labels:[]string) -> (widths:[max(len(Memory_Group),len(Memory_Level),len(Cleanup_Section),len(Overview_Section))]i32,total,longest:i32) {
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
    case .Reset_Results,.Section:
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
    id:=ui.get_id(ctx,caption if caption!="" else "Overview section" if choice==.Section else "Reset results filter")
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
    case .Section: selected=int(v.overview_section)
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
        if chosen!=selected && m.choice!=.Reset_Results && m.choice!=.Section { a.persistence.workspace_dirty=true }
        switch m.choice {
        case .Grouping: f.group=borrow_group_modes[chosen] if m.section==.Borrows else Memory_Group(chosen)
        case .Hazards: f.level=Memory_Level(chosen)
        case .Evidence: f.trace=Memory_Trace_Filter(chosen)
        case .Reset_Results: set_cleanup_section(v,Cleanup_Section(chosen))
        case .Section: memory_open_section(v,Overview_Section(chosen))
        }
        close_popup(a)
    }
}

// The counter uses the tab's unit. Findings sections count findings, and a
// row can hold several of them, so it also says how many rows show them.
memory_list_counter :: proc(list:^Memory_List,findings:bool,total,matched,rows:int)->string {
    merged:=false
    if findings { for r in list.rows { if len(r.members)>1 { merged=true; break } } }
    if !merged { return fmt.tprintf("%d / %d",rows,total) }
    return fmt.tprintf("%d / %d findings · %s",matched,total,memory_count(rows,"row","rows"))
}
memory_filter_panel :: proc(a:^Editor,total:int) {
    ctx:=&a.ui; v:=&a.cleanup_review; section:=v.overview_section
    memory_list_prepare(a,section)
    list:=&v.lists[section]; f:=&list.filter
    group,level,trace,intentional:=f.group,f.level,f.trace,f.intentional_only
    defer if group!=f.group || level!=f.level || trace!=f.trace || intentional!=f.intentional_only { a.persistence.workspace_dirty=true }
    findings:=section==.Warnings || section==.Notes
    ui.push_id(ctx,int(section)); defer ui.pop_id(ctx)
    hints:=[Overview_Section]string{.Warnings="Search warnings",.Notes="Search notes",.Allocators="Search allocators",.Owners="Search owners",.Procedures="Search procedures",.Borrows="Search backing, event or use site",.Types="Search types or fields"}
    width:=ui.get_layout(ctx).body.w
    // Wide enough for the unfiltered text, which has the most digits.
    widest:=memory_list_counter(list,findings,total,total,len(list.rows))
    count_width:=clamp(ctx.text_width(ctx.style.font,widest)+2*ctx.style.padding,48,max(48,width/3))
    clearable:=f.length>0
    clear_width:=i32(54)+ctx.style.spacing if clearable else 0
    widths:=[3]i32{max(24,width-count_width-clear_width-ctx.style.spacing),-1,0}
    if clearable { widths[1]=54; widths[2]= -1 }
    ui.layout_row(ctx,widths[:3 if clearable else 2],26)
    _=ui.textbox_raw(ctx,f.bytes[:],&f.length,ui.get_id(ctx,"Search memory rows"),ui.layout_next(ctx),hints[section],leading_icon=.SEARCH)
    if clearable && button(ctx,"Clear") { f.length=0 }
    count_rect:=ui.layout_next(ctx)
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
    counter:=memory_list_counter(list,findings,total,list.matched,list.count)
    ui.draw_control_text(ctx,fit_text(counter,f32(count_rect.w),ui_font_size(ctx.style.font)),count_rect,.SECONDARY_TEXT,{.ALIGN_CENTER})
    if changed && !list.restore_scroll { list.scroll=0; list.restore_scroll=true; list.reveal=true }
    container:=ui.get_container(ctx,"Filtered memory rows")
    // Moving the divider keeps the selected row in view.
    if container.body.h!=list.view_height {
        if list.view_height>0 && v.item>=0 { list.reveal=true; list.restore_scroll=true }
        list.view_height=container.body.h
    }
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
    // Measured before the notice below, so filtering does not move the divider.
    layout:=ui.get_layout(ctx)
    v.list_top=layout.body.y+layout.next_row-ctx.root.rect.y
    if list.selected_hidden && findings && v.item>=0 && v.item<len(v.overview.warnings) {
        // Keep the selection visible without adding it to counts or filtered exports.
        row(ctx,20); ui.caption(ctx,"Selected finding outside filters")
        title:=memory_warning_title(&v.overview,v.overview.warnings[v.item])
        row(ctx); ui.label(ctx,fit_text(title,f32(width),ui_font_size(ctx.style.font)))
    } else if list.selected_hidden && !findings {
        row(ctx)
        if button(ctx,"Show selected row outside filter") {
            f.length=0; list.reveal=true; list.restore_scroll=true; list.filtered=false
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
            case .Complete: detail=fmt.tprintf("Endpoint reached on this path · %s",detail)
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
