package main

import "core:fmt"
import "core:math"
import "core:mem"
import "core:slice"
import "core:strings"
import e "../engine"
import gfx "../desktop"
import ui "../ui"

// Each solid edge indexes outcome records. Dashed links index stores reached
// from an allocator, which need not be on any particular outcome's path.
MAP_SOURCE_LIMIT :: 10
MAP_OWNER_LIMIT :: 6
MAP_CARD_GAP :: 10
MAP_HEADING_HEIGHT :: 30
MAP_CARD_MIN_HEIGHT :: 44
MAP_CARD_EXTRA_HEIGHT :: 36
MAP_EDGE_MAX_WIDTH :: 22
MAP_RESET :: ui.Color{110,180,220,255}
MAP_EXTERNAL :: ui.Color{150,162,170,255}
MAP_FATE_ORDER :: [?]e.Memory_Fate{.Released,.Temp,.Arena,.Possibly_Released,.Stored,.Transferred,.Handed_Off,.Mixed,.Unresolved,.Unreleased}

Memory_Map_Source :: struct {
    allocators:[dynamic]int, // one allocator, several for the remainder group, none for an unresolved allocator
    outcomes,instances,sites:int,
    refs:[e.Memory_Fate][dynamic]Memory_Outcome_Ref,
    other,unresolved:bool,
}
Memory_Map_Owner :: struct { owner,stores:int }
Memory_Map_Top :: struct { entry,count,ties:int }
Memory_Map_Store :: struct { owner,store,allocator:int }
Memory_Map :: struct {
    generation:int, built:bool,
    sources:[dynamic]Memory_Map_Source, // most outcomes first; a remainder group last
    fates:[e.Memory_Fate]int,
    lifetimes:[e.Memory_Fate][e.Memory_Lifetime_State]int,
    expanded_lifetimes:bit_set[e.Memory_Lifetime_State],
    top:[e.Memory_Fate]Memory_Map_Top, // allocation-site procedure with the most outcomes
    owners:[dynamic]Memory_Map_Owner, // sorted; entries beyond MAP_OWNER_LIMIT share one card
    more_stores:int,
    store_links:map[[2]int][dynamic]Memory_Map_Store, // source card and owner (-1 for the remainder)
    total,instances,sites,allocators:int,
    show_guide,show_members:bool,
}
Memory_Map_Pick_Kind :: enum { None, Source, Fate, Edge, Owner, More_Owners, Owner_Link }
Memory_Map_Pick :: struct { kind:Memory_Map_Pick_Kind, source:int, fate:e.Memory_Fate, owner:int }

memory_map_fate_title :: proc(fate:e.Memory_Fate) -> string {
    switch fate {
    case .Released: return "Released"
    case .Temp,.Arena: return memory_fate_title(fate)
    case .Possibly_Released: return "Possibly released"
    case .Stored: return "Stored in a field or global"
    case .Transferred: return "Cleanup transferred out"
    case .Handed_Off: return "Passed outside the analysis"
    case .Mixed: return "Different outcomes per path"
    case .Unresolved: return "Outcome unresolved"
    case .Unreleased: return "No release traced"
    }
    return ""
}
memory_map_fate_tint :: proc(fate:e.Memory_Fate) -> ui.Color {
    switch fate {
    case .Released: return MEMORY_LIVE
    case .Temp,.Arena: return MAP_RESET
    case .Stored: return MEMORY_EXISTING
    case .Transferred,.Handed_Off: return MAP_EXTERNAL
    case .Possibly_Released,.Mixed,.Unresolved: return MEMORY_UNCERTAIN
    case .Unreleased: return MEMORY_END
    }
    return MAP_EXTERNAL
}
memory_map_owner_tint :: proc(status:e.Memory_Owner_Status) -> ui.Color {
    switch status {
    case .Released: return MEMORY_LIVE
    case .Arena,.Caller: return MAP_RESET
    case .Possibly_Released,.Partial_Release: return MEMORY_UNCERTAIN
    case .Temp_Escape,.No_Release: return MEMORY_END
    }
    return MAP_EXTERNAL
}
memory_map_allocator_title :: proc(a:^Editor,allocator:int) -> string {
    x:=a.cleanup_review.overview.allocators[allocator]
    if x.kind==.Context && x.interface==nil { return "context.allocator" }
    return e.memory_allocator_display(x)
}
memory_map_source_title :: proc(a:^Editor,s:Memory_Map_Source) -> string {
    if s.unresolved { return "Allocator not resolved" }
    if s.other { return fmt.tprintf("%d other allocators",len(s.allocators)) }
    return memory_map_allocator_title(a,s.allocators[0])
}
memory_map_source_detail :: proc(s:Memory_Map_Source) -> string {
    return fmt.tprintf("%s · %s · %s",memory_count(s.outcomes,"outcome","outcomes"),
        memory_count(s.instances,"instance","instances"),memory_count(s.sites,"site","sites"))
}
memory_map_share :: proc(count,total:int) -> string {
    if total==0 { return "0/0 outcomes" }
    tenths:=(count*1000+total/2)/total
    percent:=fmt.tprintf("%d.%d%%",tenths/10,tenths%10)
    if tenths%10==0 { percent=fmt.tprintf("%d%%",tenths/10) }
    if count>0 && tenths==0 { percent="<0.1%" }
    if count<total && tenths==1000 { percent=">99.9%" }
    return fmt.tprintf("%d/%d (%s)",count,total,percent)
}
memory_map_top_title :: proc(a:^Editor,m:^Memory_Map,fate:e.Memory_Fate) -> string {
    top:=m.top[fate]
    if top.count==0 { return "" }
    tie:=fmt.tprintf(" (tied with %d)",top.ties-1) if top.ties>1 else ""
    return fmt.tprintf("Largest contributor · %s · %s%s",memory_map_share(top.count,m.fates[fate]),memory_procedure_title(a,top.entry),tie)
}

memory_map_build :: proc(a:^Editor) {
    v:=&a.cleanup_review; m:=&v.map_model; o:=&v.overview
    if m.built && m.generation==v.generation { return }
    context.allocator=mem.dynamic_arena_allocator(&v.index_arena)
    m^={generation=v.generation,built=true}
    // Rank allocator cards before assigning records to the remainder group.
    weights:=make([]int,len(o.allocators),context.temp_allocator)
    for allocation in o.allocations {
        for x in allocation.outcomes { if x.allocator>=0 && x.allocator<len(weights) { weights[x.allocator]+=1 } }
    }
    order:=make([dynamic]int,context.temp_allocator)
    for weight,i in weights { if weight>0 || len(o.allocators[i].stores)>0 { append(&order,i) } }
    context.user_ptr=&weights
    slice.sort_by(order[:],proc(a,b:int)->bool {
        w:=(^[]int)(context.user_ptr)^
        return w[a]>w[b] || w[a]==w[b] && a<b
    })
    m.allocators=len(order)
    card_of:=make([]int,len(o.allocators),context.temp_allocator)
    for allocator,i in order {
        card:=min(i,MAP_SOURCE_LIMIT) if len(order)>MAP_SOURCE_LIMIT+1 else i
        if card==len(m.sources) { append(&m.sources,Memory_Map_Source{}) }
        source:=&m.sources[card]
        append(&source.allocators,allocator)
        source.other=len(source.allocators)>1
        card_of[allocator]=card
    }

    all_sites:=make(map[e.Source_Location]bool,context.temp_allocator)
    by_source:=make(map[struct {card:int, site:e.Source_Location}]bool,context.temp_allocator)
    last_instance:=make([]int,len(m.sources)+1,context.temp_allocator)
    tops:=make(map[[2]int]int,context.temp_allocator)
    unresolved:=-1
    for allocation,ai in o.allocations {
        if len(allocation.outcomes)==0 { continue }
        m.instances+=1
        site:=v.index.allocations[ai].site
        all_sites[site.source]=true
        for x,oi in allocation.outcomes {
            card:=unresolved
            if x.allocator>=0 && x.allocator<len(card_of) { card=card_of[x.allocator] }
            else if unresolved<0 {
                unresolved=len(m.sources); card=unresolved
                append(&m.sources,Memory_Map_Source{unresolved=true})
            }
            s:=&m.sources[card]
            if last_instance[card]!=ai+1 { last_instance[card]=ai+1; s.instances+=1 }
            key:=struct {card:int, site:e.Source_Location}{card,site.source}
            if key not_in by_source { by_source[key]=true; s.sites+=1 }
            ref:=Memory_Outcome_Ref{ai,oi}
            append(&s.refs[x.fate],ref)
            s.outcomes+=1; m.fates[x.fate]+=1; m.total+=1
            if x.lifetime.state!=.None { m.lifetimes[x.fate][x.lifetime.state]+=1 }
            tops[{int(x.fate),site.entry}]+=1
        }
    }
    m.sites=len(all_sites)
    for key,count in tops {
        top:=&m.top[e.Memory_Fate(key[0])]
        if count>top.count { top^={key[1],count,1} }
        else if count==top.count { top.ties+=1; top.entry=min(top.entry,key[1]) }
    }

    // A store is counted once per owner, even if multiple allocators in the
    // same card reach it. Keep a matching allocator for the store's Lifecycle.
    for owner,i in o.owners {
        if len(owner.stores)>0 { append(&m.owners,Memory_Map_Owner{i,len(owner.stores)}) }
    }
    slice.sort_by(m.owners[:],proc(a,b:Memory_Map_Owner)->bool { return a.stores>b.stores || a.stores==b.stores && a.owner<b.owner })
    m.store_links=make(map[[2]int][dynamic]Memory_Map_Store)
    store_allocators:=make([][dynamic]int,len(v.index.stores),context.temp_allocator)
    for allocator,ai in o.allocators {
        for si in allocator.stores {
            store_allocators[si].allocator=context.temp_allocator
            append(&store_allocators[si],ai)
        }
    }
    seen:=make([]int,len(m.sources),context.temp_allocator)
    for owner,i in m.owners {
        bucket:=owner.owner if i<MAP_OWNER_LIMIT else -1
        if bucket<0 { m.more_stores+=owner.stores }
        for si in o.owners[owner.owner].stores {
            for ai in store_allocators[si] {
                card:=card_of[ai]
                if seen[card]==si+1 { continue }
                seen[card]=si+1
                key:=[2]int{card,bucket}
                if key not_in m.store_links { m.store_links[key]=make([dynamic]Memory_Map_Store) }
                append(&m.store_links[key],Memory_Map_Store{owner.owner,si,ai})
            }
        }
    }
}

memory_map_summary :: proc(m:^Memory_Map) -> string {
    b:=strings.builder_make(context.temp_allocator)
    fmt.sbprintf(&b,"%s · %s · %s · %s · %s",
        memory_count(m.sites,"allocation source site","allocation source sites"),memory_count(m.instances,"modeled instance","modeled instances"),
        memory_count(m.total,"static outcome","static outcomes"),memory_count(m.allocators,"identified allocator","identified allocators"),
        memory_count(len(m.owners),"field or global","fields and globals"))
    if m.total>0 {
        order:=MAP_FATE_ORDER
        context.user_ptr=m
        slice.stable_sort_by(order[:],proc(a,b:e.Memory_Fate)->bool {
            m:=(^Memory_Map)(context.user_ptr)
            return m.fates[a]>m.fates[b]
        })
        strings.write_string(&b,"\nLargest outcome groups · ")
        for fate,i in order[:4] {
            if m.fates[fate]==0 { break }
            if i>0 { strings.write_string(&b,", ") }
            fmt.sbprintf(&b,"%s %s",strings.to_lower(memory_map_fate_title(fate),context.temp_allocator),memory_map_share(m.fates[fate],m.total))
        }
    }
    return strings.to_string(b)
}

Memory_Map_Edge :: struct { pick:Memory_Map_Pick, count:int, from,to:[2]f32, width:f32, color:ui.Color }
Memory_Map_Layout :: struct {
    sources:[]ui.Rect, fates:[e.Memory_Fate]ui.Rect, owners:[]ui.Rect, more:ui.Rect,
    columns:[3]ui.Rect, // heading positions
    edges:[dynamic]Memory_Map_Edge, height:i32,
}
memory_map_card_height :: proc(count,largest:int) -> i32 {
    if largest<=0 { return MAP_CARD_MIN_HEIGHT }
    return MAP_CARD_MIN_HEIGHT+i32(f32(MAP_CARD_EXTRA_HEIGHT)*f32(count)/f32(largest))
}
memory_map_stack :: proc(rects:[]ui.Rect,x,width:i32,heights:[]i32) -> i32 {
    y:=i32(0)
    for h,i in heights { rects[i]={x,y,width,h}; y+=h+MAP_CARD_GAP }
    return max(0,y-MAP_CARD_GAP)
}
memory_map_layout :: proc(m:^Memory_Map,o:^e.Memory_Overview,canvas:ui.Rect) -> Memory_Map_Layout {
    l:Memory_Map_Layout
    l.sources=make([]ui.Rect,len(m.sources),context.temp_allocator)
    l.owners=make([]ui.Rect,min(len(m.owners),MAP_OWNER_LIMIT),context.temp_allocator)
    l.edges=make([dynamic]Memory_Map_Edge,context.temp_allocator)
    owners:=len(l.owners)>0
    width:=clamp(canvas.w/(4 if owners else 3),218,320)
    x1:=canvas.x; x2:=canvas.x+canvas.w-width
    x0:=(x1+x2)/2 if owners else x2

    largest:=0
    for s in m.sources { largest=max(largest,s.outcomes) }
    heights:=make([]i32,len(m.sources),context.temp_allocator)
    for s,i in m.sources { heights[i]=max(60,memory_map_card_height(s.outcomes,largest)) }
    left:=memory_map_stack(l.sources,x0,width,heights)

    fates:=make([dynamic]e.Memory_Fate,context.temp_allocator); largest=0
    for fate in MAP_FATE_ORDER { if m.fates[fate]>0 { append(&fates,fate); largest=max(largest,m.fates[fate]) } }
    fate_heights:=make([]i32,len(fates),context.temp_allocator)
    for fate,i in fates {
        fate_heights[i]=memory_map_card_height(m.fates[fate],largest)
        fate_heights[i]=max(fate_heights[i],80)
        if e.memory_managed_fate(fate) { fate_heights[i]+=72 }
    }
    fate_rects:=make([]ui.Rect,len(fates),context.temp_allocator)
    middle:=memory_map_stack(fate_rects,x1,width,fate_heights)

    right:=i32(0)
    if owners {
        largest=0
        visible:=m.owners[:len(l.owners)]
        for owner in visible { largest=max(largest,owner.stores) }
        owner_heights:=make([]i32,len(visible),context.temp_allocator)
        for owner,i in visible { owner_heights[i]=max(60,memory_map_card_height(owner.stores,largest)) }
        right=memory_map_stack(l.owners,x2,width,owner_heights)
        if m.more_stores>0 { l.more={x2,right+MAP_CARD_GAP,width,44}; right+=MAP_CARD_GAP+44 }
    } else { l.owners=nil }
    l.height=max(left,middle,right)+MAP_HEADING_HEIGHT
    l.columns={{x0,canvas.y,width,MAP_HEADING_HEIGHT-6},{x1,canvas.y,width,MAP_HEADING_HEIGHT-6},{x2,canvas.y,width,MAP_HEADING_HEIGHT-6} if owners else {}}
    // Center each column against the tallest one, below the headings.
    body:=l.height-MAP_HEADING_HEIGHT; top:=canvas.y+MAP_HEADING_HEIGHT
    shift :: proc(rects:[]ui.Rect,dy:i32) { for &r in rects { r.y+=dy } }
    shift(l.sources,top+(body-left)/2)
    shift(fate_rects,top+(body-middle)/2)
    if owners { shift(l.owners,top+(body-right)/2); l.more.y+=top+(body-right)/2 }
    for fate,i in fates { l.fates[fate]=fate_rects[i] }

    // Allocators sit between the outcome records and the independent store evidence.
    largest_edge:=1
    for s in m.sources { for fate in e.Memory_Fate { largest_edge=max(largest_edge,len(s.refs[fate])) } }
    incoming:[e.Memory_Fate]int
    anchor :: proc(r:ui.Rect,before,count,total:int) -> f32 {
        if total<=0 { return f32(r.y)+f32(r.h)/2 }
        return f32(r.y)+5+f32(r.h-10)*(f32(before)+f32(count)/2)/f32(total)
    }
    for s,i in m.sources {
        before:=0
        for fate in MAP_FATE_ORDER {
            count:=len(s.refs[fate])
            if count==0 { continue }
            from:=l.sources[i]; to:=l.fates[fate]
            edge:=Memory_Map_Edge{pick={.Edge,i,fate,0},count=count,color=memory_map_fate_tint(fate)}
            edge.from={f32(from.x),anchor(from,before,count,s.outcomes)}
            edge.to={f32(to.x+to.w),anchor(to,incoming[fate],count,m.fates[fate])}
            edge.width=max(1.5,f32(MAP_EDGE_MAX_WIDTH)*f32(count)/f32(largest_edge))
            append(&l.edges,edge)
            before+=count; incoming[fate]+=count
        }
    }
    owner_cards:=len(l.owners)
    if m.more_stores>0 { owner_cards+=1 }
    for _,si in m.sources {
        from:=l.sources[si]
        for i in 0..<owner_cards {
            owner:=-1; to:=l.more; tint:=MAP_EXTERNAL
            if i<len(l.owners) {
                owner=m.owners[i].owner; to=l.owners[i]
                tint=memory_map_owner_tint(o.owners[owner].status)
            }
            count:=len(m.store_links[{si,owner}])
            if count==0 { continue }
            edge:=Memory_Map_Edge{pick={.Owner_Link,si,{},owner},count=count,width=2.5,color=tint}
            edge.from={f32(from.x+from.w),anchor(from,i,1,owner_cards)}
            edge.to={f32(to.x),anchor(to,si,1,len(m.sources))}
            append(&l.edges,edge)
        }
    }
    return l
}
memory_map_curve :: proc(from,to:[2]f32,t:f32) -> [2]f32 {
    mid:=(from.x+to.x)*0.5
    return gfx.cubic_point(from,{mid,from.y},{mid,to.y},to,t)
}
MAP_CURVE_STEPS :: 24
memory_map_edge_distance :: proc(edge:Memory_Map_Edge,p:[2]f32) -> f32 {
    best:=max(f32)
    previous:=edge.from
    for i in 1..=MAP_CURVE_STEPS {
        next:=memory_map_curve(edge.from,edge.to,f32(i)/MAP_CURVE_STEPS)
        d:=next-previous; length:=d.x*d.x+d.y*d.y
        t:=clamp(((p.x-previous.x)*d.x+(p.y-previous.y)*d.y)/length,0,1) if length>0 else 0
        q:=previous+d*t; best=min(best,math.sqrt((p.x-q.x)*(p.x-q.x)+(p.y-q.y)*(p.y-q.y)))
        previous=next
    }
    return best
}
// The card or edge under a point, and whether it is a card.
memory_map_target :: proc(m:^Memory_Map,l:^Memory_Map_Layout,p:ui.Vec2) -> (Memory_Map_Pick,bool) {
    for r,i in l.sources { if ui.contains(r,p) { return {.Source,i,{},0},true } }
    for fate in e.Memory_Fate { if r:=l.fates[fate]; r.w>0 && ui.contains(r,p) { return {.Fate,0,fate,0},true } }
    for r,i in l.owners { if ui.contains(r,p) { return {.Owner,0,{},m.owners[i].owner},true } }
    if l.more.w>0 && ui.contains(l.more,p) { return {kind=.More_Owners},true }
    // Among the edges under the pointer, the one whose center line is closest.
    best:Memory_Map_Pick; nearest:=max(f32)
    point:=[2]f32{f32(p.x),f32(p.y)}
    for edge in l.edges {
        d:=memory_map_edge_distance(edge,point)
        if d<=edge.width/2+4 && d<nearest { nearest=d; best=edge.pick }
    }
    return best,false
}
// Whether a card or edge belongs to the picked or hovered element.
memory_map_related :: proc(pick,element:Memory_Map_Pick) -> bool {
    if pick.kind==.None || pick==element { return true }
    if pick.kind!=.Edge && pick.kind!=.Owner_Link && (element.kind==.Edge || element.kind==.Owner_Link) {
        return memory_map_related(element,pick)
    }
    switch pick.kind {
    case .Edge: return element.kind==.Source && element.source==pick.source || element.kind==.Fate && element.fate==pick.fate
    case .Owner_Link:
        return element.kind==.Source && element.source==pick.source ||
               element.kind==.Owner && element.owner==pick.owner || element.kind==.More_Owners && pick.owner<0
    case .None,.Source,.Fate,.Owner,.More_Owners:
    }
    return false
}

memory_map_card :: proc(ctx:^ui.Context,r:ui.Rect,title,detail,caption:string,tint:ui.Color,selected,hovered,dim:bool) {
    fill:=ctx.style.colors[.SELECTION_BG] if selected else ctx.style.colors[.BUTTON_HOVER] if hovered else ctx.style.colors[.BUTTON]
    ui.draw_surface(ctx,r,ctx.style.colors[.ACCENT if selected else .BORDER])
    ui.draw_surface(ctx,{r.x+1,r.y+1,r.w-2,r.h-2},fill,2)
    stripe:=tint; if dim { stripe.a=90 }
    ui.draw_rect(ctx,{r.x+1,r.y+3,5,r.h-6},stripe)
    role:=ui.Role.SECONDARY_TEXT if dim else ui.Role.TITLE_TEXT
    ui.draw_control_text(ctx,fit_text(title,f32(r.w-18),16),{r.x+6,r.y+3,r.w-10,19},role)
    ui.draw_control_text(ctx,fit_text(detail,f32(r.w-18),14),{r.x+6,r.y+21,r.w-10,18},.SECONDARY_TEXT)
    if caption!="" && r.h>=60 { ui.draw_control_text(ctx,fit_text(caption,f32(r.w-18),14),{r.x+6,r.y+38,r.w-10,18},.SECONDARY_TEXT) }
}
memory_map_owner_title :: proc(o:^e.Memory_Overview,m:^Memory_Map,owner:int) -> string {
    if owner<0 { return fmt.tprintf("%d other fields and globals",len(m.owners)-MAP_OWNER_LIMIT) }
    return o.owners[owner].label
}
memory_map_describe :: proc(a:^Editor,m:^Memory_Map,p:Memory_Map_Pick) -> string {
    o:=&a.cleanup_review.overview
    switch p.kind {
    case .None: return ""
    case .Source: return fmt.tprintf("%s  ·  %s",memory_map_source_title(a,m.sources[p.source]),memory_map_source_detail(m.sources[p.source]))
    case .Fate: return fmt.tprintf("%s · %s of all outcomes",memory_map_fate_title(p.fate),memory_map_share(m.fates[p.fate],m.total))
    case .Edge:
        s:=m.sources[p.source]
        return fmt.tprintf("%s → %s · %s with %s and this outcome",memory_map_source_title(a,s),
            memory_map_fate_title(p.fate),memory_count(len(s.refs[p.fate]),"record","records"),
            "an unresolved allocator" if s.unresolved else "an allocator in this group" if s.other else "this allocator")
    case .Owner:
        owner:=o.owners[p.owner]
        return fmt.tprintf("%s  ·  %s  ·  %s",owner.label,memory_owner_status(owner.status),memory_count(len(owner.stores),"store","stores"))
    case .More_Owners: return fmt.tprintf("%s · %s",memory_map_owner_title(o,m,-1),memory_count(m.more_stores,"store","stores"))
    case .Owner_Link:
        return fmt.tprintf("%s → %s · %s where the stored value traces back to %s",memory_map_source_title(a,m.sources[p.source]),
            memory_map_owner_title(o,m,p.owner),memory_count(len(m.store_links[{p.source,p.owner}]),"store","stores"),
            "an allocator in this group" if m.sources[p.source].other else "this allocator")
    }
    return ""
}

memory_map_pick :: proc(a:^Editor,p:Memory_Map_Pick) {
    v:=&a.cleanup_review; m:=&v.map_model
    v.tracking.panel=false
    if p!=v.map_pick { m.expanded_lifetimes={}; m.show_members=false }
    switch p.kind {
    case .None: v.map_pick={}; memory_overview_select(v,-1)
    case .Source:
        s:=m.sources[p.source]
        v.map_pick=p; memory_switch_list(v,.Allocators)
        memory_overview_select(v,s.allocators[0] if len(s.allocators)==1 else -1)
    case .Fate,.Edge:
        v.map_pick=p; memory_switch_list(v,.Allocators)
        item:= -1
        if p.kind==.Edge && len(m.sources[p.source].allocators)==1 { item=m.sources[p.source].allocators[0] }
        memory_overview_select(v,item)
    case .Owner,.Owner_Link: v.map_pick=p; memory_switch_list(v,.Owners); memory_overview_select(v,p.owner)
    case .More_Owners: v.map_pick=p; memory_switch_list(v,.Owners); memory_overview_select(v,-1)
    }
}

memory_map_panel :: proc(a:^Editor,rect:gfx.Rectangle) {
    ctx:=&a.ui; v:=&a.cleanup_review
    if !panel(ctx,"Memory map",rect) { return }; defer ui.end_window(ctx)
    memory_page_tabs(a)
    if !catalog_syntax_ready(a) { row(ctx); ui.label(ctx,"Waiting for the project index…"); return }
    memory_map_build(a); m:=&v.map_model
    row(ctx,20); ui.text(ctx,memory_map_summary(m))
    row(ctx,20); ui.text(ctx,"Solid line width counts outcomes. Dashed lines connect allocators to stores in fields and globals.")
    row(ctx,22); ui.disclosure(ctx,"How to read the counts",&m.show_guide)
    if m.show_guide {
        row(ctx,18); ui.text(ctx,"Source site · One allocation expression in the source code.")
        row(ctx,18); ui.text(ctx,"Modeled instance · One analyzed visit to that expression. A loop can produce several visits.")
        row(ctx,18); ui.text(ctx,"Outcome · One recorded result for an instance. Callers, allocators and alternative paths can give it several results. These are static counts. Runtime frequency and bytes require measurements.")
        row(ctx,18); ui.text(ctx,"Shares · Each outcome group shows its share of the project total. Its largest contributor is the procedure whose allocation sites supplied the most records in that group.")
        row(ctx,18); ui.text(ctx,"Stop reason · Why the evidence trail ends, such as a release, shared storage or a search limit. Select a row to inspect its Lifecycle.")
        row(ctx,18); ui.text(ctx,"Store · One indexed write to a field or global. A write can have several possible source allocators and appear on several dashed links.")
    }
    if len(m.sources)==0 { return }
    row(ctx,-1); ui.begin_panel(ctx,"Memory map canvas"); defer ui.end_panel(ctx)
    width:=max(ui.get_layout(ctx).body.w,900 if len(m.owners)>0 else 560)
    probe:=memory_map_layout(m,&v.overview,{0,0,width,0})
    ui.layout_row(ctx,[]i32{width},probe.height+8); canvas:=ui.layout_next(ctx)
    canvas.y+=4
    l:=memory_map_layout(m,&v.overview,canvas)

    hovered:Memory_Map_Pick; on_card:=false
    if ui.hot(ctx,canvas) { hovered,on_card=memory_map_target(m,&l,ctx.mouse_pos) }
    if ui.pressed_over(ctx,canvas) {
        ui.set_focus(ctx,0)
        pick,_:=memory_map_target(m,&l,ctx.press_point)
        memory_map_pick(a,pick)
    }
    focus:=v.map_pick if hovered.kind==.None else hovered

    headings:=[3]string{"Allocators","Allocation outcomes","Fields and globals receiving stores"}
    for r,i in l.columns { if r.w>0 { ui.draw_control_text(ctx,headings[i],r,.SECONDARY_TEXT) } }

    // Edges first, the related ones on top.
    for pass in 0..<2 {
        for edge in l.edges {
            related:=memory_map_related(focus,edge.pick)
            if related!=(pass==1) { continue }
            color:=edge.color
            color.a=40 if !related else 210 if edge.pick==focus || edge.pick==v.map_pick else 130
            ui.draw_wire(ctx,edge.from,edge.to,edge.width,color,edge.pick.kind==.Owner_Link)
        }
    }
    dim :: proc(l:^Memory_Map_Layout,focus,element:Memory_Map_Pick) -> bool {
        if memory_map_related(focus,element) { return false }
        for edge in l.edges {
            if memory_map_related(focus,edge.pick) && memory_map_related(element,edge.pick) { return false }
        }
        return true
    }
    for s,i in m.sources {
        pick:=Memory_Map_Pick{.Source,i,{},0}
        tint:=ctx.style.colors[.ACCENT] if !s.unresolved else MEMORY_UNCERTAIN
        memory_map_card(ctx,l.sources[i],memory_map_source_title(a,s),memory_count(s.outcomes,"outcome","outcomes"),
            fmt.tprintf("%s · %s",memory_count(s.instances,"instance","instances"),memory_count(s.sites,"source site","source sites")),
            tint,v.map_pick==pick,hovered==pick,dim(&l,focus,pick))
    }
    for fate in e.Memory_Fate {
        r:=l.fates[fate]; if r.w==0 { continue }
        pick:=Memory_Map_Pick{.Fate,0,fate,0}
        managed:=e.memory_managed_fate(fate)
        top:=m.top[fate]
        caption:=fmt.tprintf("Largest contributor · %s",memory_procedure_title(a,top.entry))
        memory_map_card(ctx,r,memory_map_fate_title(fate),fmt.tprintf("%s of all outcomes",memory_map_share(m.fates[fate],m.total)),caption,
            memory_map_fate_tint(fate),v.map_pick==pick,hovered==pick,dim(&l,focus,pick))
        share:=fmt.tprintf("%s of this group%s",memory_map_share(top.count,m.fates[fate])," · tied" if top.ties>1 else "")
        ui.draw_control_text(ctx,fit_text(share,f32(r.w-18),14),{r.x+6,r.y+56,r.w-10,18},.SECONDARY_TEXT)
        if managed {
            y:=r.y+75
            for state in e.Memory_Lifetime_State {
                if state==.None { continue }
                label:=fmt.tprintf("%d  %s",m.lifetimes[fate][state],e.memory_lifetime_label(state))
                ui.draw_control_text(ctx,fit_text(label,f32(r.w-18),14),{r.x+6,y,r.w-10,18},.SECONDARY_TEXT)
                y+=18
            }
        }
    }
    for owner,i in m.owners {
        if i>=len(l.owners) { break }
        pick:=Memory_Map_Pick{.Owner,0,{},owner.owner}
        slot:=v.overview.owners[owner.owner]
        memory_map_card(ctx,l.owners[i],slot.label,memory_count(owner.stores,"store","stores"),memory_owner_status(slot.status),
            memory_map_owner_tint(slot.status),v.map_pick==pick,hovered==pick,dim(&l,focus,pick))
    }
    if l.more.w>0 {
        pick:=Memory_Map_Pick{kind=.More_Owners}
        memory_map_card(ctx,l.more,memory_map_owner_title(&v.overview,m,-1),memory_count(m.more_stores,"store","stores"),"",MAP_EXTERNAL,v.map_pick==pick,hovered==pick,dim(&l,focus,pick))
    }
    // Describe the hovered edge next to the pointer.
    if hovered.kind!=.None && !on_card {
        text:=memory_map_describe(a,m,hovered)
        bounds:=ui.clip(ctx)
        w:=min(ctx.text_width(ctx.style.font,text)+16,bounds.w)
        tip:=ui.Rect{min(ctx.mouse_pos.x+14,bounds.x+bounds.w-w),min(ctx.mouse_pos.y+16,bounds.y+bounds.h-24),w,24}
        ui.draw_surface(ctx,tip,ctx.style.colors[.BORDER]); ui.draw_surface(ctx,{tip.x+1,tip.y+1,tip.w-2,tip.h-2},ctx.style.colors[.CHROME],2)
        ui.draw_control_text(ctx,text,tip,.TEXT)
    }
}

memory_map_shows_details :: proc(v:^Cleanup_Review_View) -> bool {
    return v.page==.Map && v.map_pick.kind!=.None
}

// Use the same references for the cards, weighted edges and selectable rows.
memory_map_outcomes :: proc(m:^Memory_Map,p:Memory_Map_Pick) -> []Memory_Outcome_Ref {
    if p.kind==.Edge { return m.sources[p.source].refs[p.fate][:] }
    rows:=make([dynamic]Memory_Outcome_Ref,context.temp_allocator)
    if p.kind==.Source {
        for fate in MAP_FATE_ORDER { append(&rows,..m.sources[p.source].refs[fate][:]) }
    } else if p.kind==.Fate {
        for s in m.sources { append(&rows,..s.refs[p.fate][:]) }
    }
    return rows[:]
}

memory_map_stores :: proc(m:^Memory_Map,o:^e.Memory_Overview,p:Memory_Map_Pick) -> []Memory_Map_Store {
    if p.kind==.Owner_Link { return m.store_links[{p.source,p.owner}][:] }
    rows:=make([dynamic]Memory_Map_Store,context.temp_allocator)
    for owner,i in m.owners {
        if p.kind==.Owner && p.owner!=owner.owner || p.kind==.More_Owners && i<MAP_OWNER_LIMIT { continue }
        for si in o.owners[owner.owner].stores { append(&rows,Memory_Map_Store{owner.owner,si,-1}) }
    }
    return rows[:]
}

memory_map_outcome_rows :: proc(a:^Editor,refs:[]Memory_Outcome_Ref) {
    ctx:=&a.ui; v:=&a.cleanup_review; o:=&v.overview
    for ref,i in refs {
        row(ctx,40); r:=ui.layout_next(ctx)
        if ui.intersection(ui.clip(ctx),r).h<=0 { continue }
        x:=o.allocations[ref.allocation].outcomes[ref.outcome]
        site:=v.index.allocations[ref.allocation].site
        title:=fmt.tprintf("%s · %s",memory_site_place(a,site),memory_outcome_caller(a,x.call))
        if x.result!="" { title=fmt.tprintf("%s   ·   %s",x.result,title) }
        evidence:=memory_lifetime_detail(a,x.lifetime) if x.lifetime.state!=.None else memory_first_line(site.text)
        name:="Allocator not resolved"
        if x.allocator>=0 && x.allocator<len(o.allocators) { name=memory_map_allocator_title(a,x.allocator) }
        detail:=fmt.tprintf("%s · %s · %s",name,memory_map_fate_title(x.fate),evidence)
        sel:=v.path_choice.selection
        selected:=v.path_choice.valid && e.memory_outcome_selection(sel) && sel.index==ref.allocation && sel.outcome==ref.outcome
        if memory_overview_row_at(ctx,r,title,detail,i,selected) {
            memory_outcome_select(v,ref)
            if x.call!=0 { v.site=e.memory_outcome_site(&v.index,ref.allocation,x) }
        }
    }
}

memory_map_details :: proc(a:^Editor) {
    ctx:=&a.ui; v:=&a.cleanup_review; m:=&v.map_model; o:=&v.overview; p:=v.map_pick
    row(ctx,22); ui.text(ctx,memory_map_describe(a,m,p))
    if p.kind==.Owner || p.kind==.Source && len(m.sources[p.source].allocators)==1 {
        row(ctx,22)
        if button(ctx,"Open owner in Overview" if p.kind==.Owner else "Open allocator in Overview") { v.page=.Overview; return }
    }
    if p.kind==.Owner || p.kind==.Owner_Link || p.kind==.More_Owners {
        stores:=memory_map_stores(m,o,p)
        row(ctx,22); ui.heading(ctx,fmt.tprintf("Indexed stores (%d)",len(stores)))
        for ref,i in stores {
            row(ctx,40); r:=ui.layout_next(ctx)
            if ui.intersection(ui.clip(ctx),r).h<=0 { continue }
            site:=v.index.stores[ref.store].site
            title:=fmt.tprintf("%s · %s",o.owners[ref.owner].label,memory_site_place(a,site))
            detail:=memory_first_line(site.text)
            if ref.allocator>=0 { detail=fmt.tprintf("Via %s · %s",memory_map_allocator_title(a,ref.allocator),detail) }
            choice:=Memory_Path_Choice{true,{.Store,ref.store,ref.allocator}}
            if memory_overview_row_at(ctx,r,title,detail,i,v.path_choice==choice) {
                v.path_choice=choice; v.path_step= -1; v.subject={.Store,ref.store}
                v.site=site; v.has_site=true; v.site_reset= -1
            }
        }
        return
    }
    if p.kind==.Fate { row(ctx,20); ui.text(ctx,memory_map_top_title(a,m,p.fate)) }
    refs:=memory_map_outcomes(m,p)
    if p.kind==.Source && m.sources[p.source].other {
        members:=m.sources[p.source].allocators[:]
        row(ctx,22); ui.disclosure(ctx,fmt.tprintf("Included allocators (%d)",len(members)),&m.show_members)
        if m.show_members {
            counts:=make(map[int]int,context.temp_allocator)
            for ref in refs { counts[o.allocations[ref.allocation].outcomes[ref.outcome].allocator]+=1 }
            for ai in members { row(ctx,20); ui.text(ctx,fmt.tprintf("%s · %s",memory_map_allocator_title(a,ai),memory_count(counts[ai],"outcome","outcomes"))) }
        }
    }
    row(ctx,22); ui.heading(ctx,fmt.tprintf("Outcome records (%d)",len(refs)))
    if p.kind==.Source || !e.memory_managed_fate(p.fate) {
        memory_map_outcome_rows(a,refs)
        return
    }
    groups:[e.Memory_Lifetime_State][dynamic]Memory_Outcome_Ref
    for ref in refs {
        state:=o.allocations[ref.allocation].outcomes[ref.outcome].lifetime.state
        groups[state].allocator=context.temp_allocator
        append(&groups[state],ref)
    }
    for state in e.Memory_Lifetime_State {
        group:=groups[state][:]
        if len(group)==0 { continue }
        open:=state in m.expanded_lifetimes
        row(ctx); ui.disclosure(ctx,fmt.tprintf("%s (%d)",e.memory_lifetime_label(state),len(group)),&open)
        if !open { m.expanded_lifetimes-={state}; continue }
        m.expanded_lifetimes+={state}
        ui_id(ctx,int(state)); memory_map_outcome_rows(a,group); ui.pop_id(ctx)
    }
}
