package main

import "core:fmt"
import "core:mem"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:sync"
import e "../engine"
import ui "../ui"

SCOPE_ROW_HEIGHT :: 28
SCOPE_CARD_HEIGHT :: 50
SCOPE_FOOTER_HEIGHT :: 76
SCOPE_NARROW :: 640

// What a scope includes, from the call graph alone. Applying the scope also
// traces values across its boundary, which can take seconds.
Memory_Scope_Size :: struct { procedures,sites,uncertain:int }
Memory_Scope_Heading :: enum { None, Starts, Package, Caller }
Memory_Scope_Row :: struct {
    choice:e.Memory_Scope,
    heading:Memory_Scope_Heading, // a heading keeps its procedure in choice.entry
    count:int,                    // rows under a heading
    sized:bool, size:Memory_Scope_Size,
}
Memory_Scope_Start :: struct { entry:int, size:Memory_Scope_Size }
Memory_Scope_Picker :: struct {
    prepared:bool,
    mode:e.Memory_Scope_Kind,
    search:Text_Buffer,
    rows:[dynamic]Memory_Scope_Row, // in index_arena, rebuilt for each mode and search
    rows_ready,reveal,focus_search:bool,
    starts:[dynamic]Memory_Scope_Start, // procedures nothing else calls, largest scope first
    starts_ready:bool,
    pick:e.Memory_Scope, // .Project until a row is selected
    pick_size:Memory_Scope_Size,
    applying:bool, // service_memory_scope is filtering for pick
    called:map[int]bool, // procedures with a caller other than themselves
    sites:map[int]int, // allocation source sites by procedure, as counted by the Map
    site_total:int,
}

// Wait for the dialog. Most visits to the Map never open it.
memory_scope_picker_prepare :: proc(a:^Editor) {
    v:=&a.cleanup_review; p:=&v.scope.picker
    if p.prepared { return }
    context.allocator=mem.dynamic_arena_allocator(&v.index_arena)
    p^={prepared=true}
    p.called=e.memory_scope_called(&v.index,&v.scope.graph)
    p.rows=make([dynamic]Memory_Scope_Row); p.starts=make([dynamic]Memory_Scope_Start)
    p.sites=make(map[int]int)
    seen:=make(map[e.Source_Location]bool,context.temp_allocator)
    for allocation,i in v.scope.full.allocations {
        site:=v.index.allocations[i].site
        if len(allocation.outcomes)==0 || seen[site.source] { continue }
        seen[site.source]=true; p.sites[site.entry]+=1; p.site_total+=1
    }
}

// Start on the applied scope, or on an empty choice of another kind.
memory_scope_picker_open :: proc(a:^Editor,kind:e.Memory_Scope_Kind) {
    memory_scope_picker_prepare(a)
    s:=&a.cleanup_review.scope; p:=&s.picker; current:=s.projection.reach.scope
    p.mode=kind if kind!=.Project else .Entry
    memory_scope_cancel(&a.cleanup_review)
    p.search={}; p.rows_ready=false
    p.reveal=true; p.focus_search=true
    p.pick={}; p.pick_size={}
    if current.kind==p.mode { p.pick=current; p.pick_size=memory_scope_size(a,current) }
}

memory_scope_size :: proc(a:^Editor,choice:e.Memory_Scope)->(size:Memory_Scope_Size) {
    context.allocator=context.temp_allocator
    v:=&a.cleanup_review; s:=&v.scope
    reach:=e.memory_reach(&v.index,a.catalog,&s.graph,choice)
    size.procedures=len(reach.entries); size.uncertain=len(reach.uncertain)
    for entry in reach.entries { size.sites+=s.picker.sites[entry] }
    return
}

memory_scope_row_text :: proc(a:^Editor,choice:e.Memory_Scope)->(title,place:string) {
    context.allocator=context.temp_allocator
    v:=&a.cleanup_review
    #partial switch choice.kind {
    case .Entry:
        return memory_procedure_title(a,choice.entry),fmt.tprintf("%s:%d",memory_list_place(a,choice.entry).file,a.catalog.entries[choice.entry].source.line)
    case .Package:
        place=filepath.dir(memory_list_place(a,choice.entry).file)
        if place=="" || place=="." { place="Project folder" }
        return a.catalog.entries[choice.entry].package_name,place
    case .Subtree:
        site:=v.index.call_sites[choice.call]
        place=fmt.tprintf("%s:%d:%d",filepath.base(site.source.file),site.source.line,site.source.column)
        if visit:=e.memory_iteration_title(&v.index,site); visit!="" { place=fmt.tprintf("%s · %s",place,visit) }
        return memory_first_line(site.text),place
    }
    return
}

memory_scope_matches :: proc(a:^Editor,query:string,choice:e.Memory_Scope,loose:bool)->bool {
    if query=="" { return true }
    title,place:=memory_scope_row_text(a,choice)
    caller:=""
    if choice.kind==.Subtree {
        site:=a.cleanup_review.index.call_sites[choice.call]
        caller=fmt.tprintf("%s %s",memory_procedure_title(a,site.entry),memory_list_place(a,site.entry).file)
    }
    text:=strings.to_lower(fmt.tprintf("%s %s %s",title,caller,place),context.temp_allocator)
    return e.fuzzy_match_lowered(query,text) if loose else strings.contains(text,query)
}

// The program's main procedure and its threads belong above small callbacks.
memory_scope_starts :: proc(a:^Editor)->[]Memory_Scope_Start {
    s:=&a.cleanup_review.scope; p:=&s.picker
    if p.starts_ready { return p.starts[:] }
    p.starts_ready=true
    for entry in s.graph.procedures {
        if p.called[entry] { continue }
        append(&p.starts,Memory_Scope_Start{entry,memory_scope_size(a,{kind=.Entry,entry=entry})})
    }
    slice.stable_sort_by(p.starts[:],proc(a,b:Memory_Scope_Start)->bool { return a.size.procedures>b.size.procedures })
    return p.starts[:]
}

// List starting points and then each package. Calls are listed under the
// procedure that makes them.
memory_scope_build_rows :: proc(a:^Editor) {
    s:=&a.cleanup_review.scope; p:=&s.picker
    p.rows_ready=true
    Item :: struct { group,entry:int, start:^Memory_Scope_Start }
    items:=make([dynamic]Item,context.temp_allocator)
    if p.mode==.Entry { for &start in memory_scope_starts(a) { append(&items,Item{0,start.entry,&start}) } }
    packages:=make(map[string]int,context.temp_allocator)
    for entry in s.graph.procedures {
        path:=a.catalog.entries[entry].package_path
        group,listed:=packages[path]
        if !listed { group=len(packages)+1; packages[path]=group }
        if p.mode==.Package && listed || p.mode==.Entry && !p.called[entry] { continue }
        append(&items,Item{group=group,entry=entry})
    }
    slice.stable_sort_by(items[:],proc(a,b:Item)->bool { return a.group<b.group })

    add :: proc(p:^Memory_Scope_Picker,heading:^int,kind:Memory_Scope_Heading,entry:int,row:Memory_Scope_Row) {
        if heading^<0 && kind!=.None {
            heading^=len(p.rows)
            append(&p.rows,Memory_Scope_Row{choice={entry=entry},heading=kind})
        }
        if heading^>=0 { p.rows[heading^].count+=1 }
        append(&p.rows,row)
    }
    query:=strings.to_lower(text_get(&p.search),context.temp_allocator)
    // Match scattered letters only when nothing contains the text as typed.
    for loose in ([2]bool{false,true}) {
        clear(&p.rows)
        heading,last:= -1,-1
        for item in items {
            if p.mode==.Subtree {
                heading= -1
                calls:=s.graph.calls[item.entry]
                for call in calls {
                    choice:=e.Memory_Scope{kind=.Subtree,call=call}
                    if memory_scope_matches(a,query,choice,loose) { add(p,&heading,.Caller,item.entry,{choice=choice}) }
                }
                continue
            }
            choice:=e.Memory_Scope{kind=p.mode,entry=item.entry}
            if p.mode==.Package { choice.package_path=a.catalog.entries[item.entry].package_path }
            if !memory_scope_matches(a,query,choice,loose) { continue }
            if item.group!=last { last=item.group; heading= -1 }
            row:=Memory_Scope_Row{choice=choice}
            if item.start!=nil { row.size=item.start.size; row.sized=true }
            add(p,&heading,.None if p.mode==.Package else .Starts if item.group==0 else .Package,item.entry,row)
        }
        if len(p.rows)>0 || query=="" { break }
    }
}

// Selecting only previews. A second click or Enter on the same row applies it.
// Another choice replaces one that is still being applied.
memory_scope_select :: proc(a:^Editor,row:^Memory_Scope_Row,again_applies:bool) {
    p:=&a.cleanup_review.scope.picker
    if p.pick==row.choice { if again_applies { p.applying=true }; return }
    if !row.sized { row.size=memory_scope_size(a,row.choice); row.sized=true }
    memory_scope_cancel(&a.cleanup_review)
    p.pick=row.choice; p.pick_size=row.size
}

memory_scope_text :: proc(ctx:^ui.Context,text:string,r:ui.Rect,role:ui.Role,emphasis:=false) {
    regular:=ctx.style.font; defer ctx.style.font=regular
    if emphasis { ctx.style.font=ctx.style.emphasis_font }
    ui.draw_control_text(ctx,fit_text(text,f32(max(0,r.w-2*ctx.style.padding)),16,heading_font if emphasis else ui_font),r,role)
}
memory_scope_number :: proc(ctx:^ui.Context,text:string,r:ui.Rect,role:ui.Role) {
    if r.w<=0 { return }
    w:=ctx.text_width(ctx.style.font,text)+2*ctx.style.padding
    ui.draw_control_text(ctx,text,{r.x+r.w-w,r.y,w,r.h},role)
}

// The scope in effect, with the way back to the whole project beside it.
memory_scope_current :: proc(a:^Editor)->(reset:bool) {
    ctx:=&a.ui; scope:=a.cleanup_review.scope.projection.reach.scope
    row(ctx,34); r:=ui.layout_next(ctx)
    ui.draw_surface(ctx,r,ctx.style.colors[.CHROME])
    ui.draw_rect(ctx,{r.x,r.y,3,r.h},ctx.style.colors[.ACCENT])
    caption:="Showing now"
    x:=r.x+6; w:=ctx.text_width(ctx.style.font,caption)+2*ctx.style.padding
    ui.draw_control_text(ctx,caption,{x,r.y,w,r.h},.SECONDARY_TEXT)
    x+=w; right:=r.x+r.w
    if scope.kind!=.Project {
        label:="Show whole project"
        button_w:=min(ctx.text_width(ctx.style.font,label)+28,r.w/2)
        right-=button_w+4
        ui.layout_set_next(ctx,{right,r.y+4,button_w,r.h-8},false)
        reset=button(ctx,label)
    }
    memory_scope_text(ctx,memory_scope_label(a,scope),{x,r.y,max(0,right-x),r.h},.TITLE_TEXT,emphasis=true)
    return
}

memory_scope_cards :: proc(a:^Editor) {
    ctx:=&a.ui; p:=&a.cleanup_review.scope.picker
    Card :: struct { kind:e.Memory_Scope_Kind, title,detail,short:string }
    cards:=[3]Card{
        {.Entry,"Entry procedure","A procedure and everything it calls","And all it calls"},
        {.Package,"Package","Procedures declared in a package","Its own procedures"},
        {.Subtree,"Call subtree","One call and everything it leads to","And all it leads to"},
    }
    columns(ctx,3,SCOPE_CARD_HEIGHT)
    for card in cards {
        r:=ui.layout_next(ctx)
        id:=ui.get_id(ctx,card.title)
        pressed:=ui.button_pressed(ctx,id,r)
        if pressed && p.mode!=card.kind { memory_scope_picker_open(a,card.kind) }
        selected:=p.mode==card.kind; colors:=&ctx.style.colors
        ui.draw_surface(ctx,r,colors[.ACCENT if selected || ctx.focus_id==id else .BORDER])
        ui.draw_surface(ctx,{r.x+1,r.y+1,r.w-2,r.h-2},colors[.SELECTION_BG if selected else .BUTTON_HOVER if ui.hot(ctx,r) else .BUTTON],2)
        ui.draw_icon(ctx,.RADIO_ON if selected else .RADIO_OFF,{r.x+8,r.y+8,16,16},colors[.ACCENT if selected else .SECONDARY_TEXT])
        text:=ui.Rect{r.x+26,r.y+5,max(0,r.w-28),21}
        memory_scope_text(ctx,card.title,text,.TITLE_TEXT,emphasis=true)
        text.y+=20
        fits:=ctx.text_width(ctx.style.font,card.detail)+2*ctx.style.padding<=text.w
        memory_scope_text(ctx,card.detail if fits else card.short,text,.TEXT if selected else .SECONDARY_TEXT)
    }
}

Memory_Scope_Columns :: struct { title,place,procedures,sites:ui.Rect }
memory_scope_columns :: proc(r:ui.Rect)->(c:Memory_Scope_Columns) {
    narrow:=r.w<SCOPE_NARROW
    sites:i32=60 if narrow else 130
    procedures:i32=0 if narrow else 156
    place:=r.w*36/100 if narrow else min(r.w*30/100,280)
    c.title={r.x,r.y,max(0,r.w-place-procedures-sites),r.h}
    c.place={c.title.x+c.title.w,r.y,place,r.h}
    c.procedures={c.place.x+c.place.w,r.y,procedures,r.h}
    c.sites={c.procedures.x+c.procedures.w,r.y,sites,r.h}
    return
}

memory_scope_list :: proc(a:^Editor) {
    ctx:=&a.ui; s:=&a.cleanup_review.scope; p:=&s.picker
    pad,indent:=ctx.style.padding,i32(20)
    titles:=[e.Memory_Scope_Kind][2]string{.Project={},.Entry={"Procedure","Declared at"},.Package={"Package","Folder"},.Subtree={"Call","Location"}}
    row(ctx,22); header:=ui.layout_next(ctx)
    // Leave room for the scrollbar so the numbers stay under their titles.
    width:=max(0,header.w-2*pad-ctx.style.scrollbar_size)
    top:=memory_scope_columns({header.x+pad,header.y,width,header.h})
    memory_scope_text(ctx,titles[p.mode][0],{top.title.x+indent,top.title.y,max(0,top.title.w-indent),top.title.h},.SECONDARY_TEXT)
    memory_scope_text(ctx,titles[p.mode][1],top.place,.SECONDARY_TEXT)
    memory_scope_number(ctx,"Procedures included",top.procedures,.SECONDARY_TEXT)
    memory_scope_number(ctx,"Sites" if width<SCOPE_NARROW else "Allocation sites",top.sites,.SECONDARY_TEXT)

    name:="Scope choices"
    list:=ui.get_container(ctx,name)
    list.content_size={0,i32(len(p.rows))*SCOPE_ROW_HEIGHT}
    if p.reveal {
        p.reveal=false; list.scroll={}
        for r,i in p.rows { if r.heading==.None && r.choice==p.pick { list.scroll.y=max(0,i32(i)-3)*SCOPE_ROW_HEIGHT; break } }
    }
    row(ctx,-(SCOPE_FOOTER_HEIGHT+ctx.style.spacing)-1); ui.begin_panel(ctx,name); defer ui.end_panel(ctx)
    if len(p.rows)==0 {
        row(ctx); ui.text(ctx,"No matches. Try part of a name or file." if p.search.length>0 else "Nothing to choose here.")
        return
    }
    row(ctx,i32(len(p.rows))*SCOPE_ROW_HEIGHT); area:=ui.layout_next(ctx); view:=ui.clip(ctx)
    first:=max(0,int((view.y-area.y)/SCOPE_ROW_HEIGHT))
    last:=min(len(p.rows),int((view.y+view.h-area.y)/SCOPE_ROW_HEIGHT)+1)
    for i in first..<last {
        item:=&p.rows[i]
        r:=ui.Rect{area.x,area.y+i32(i)*SCOPE_ROW_HEIGHT,area.w,SCOPE_ROW_HEIGHT}
        if item.heading!=.None {
            label:=""
            switch item.heading {
            case .None:
            case .Starts: label="Starting points · not called by other project code"
            case .Package: label=memory_list_place(a,item.choice.entry).pkg
            case .Caller: label=fmt.tprintf("Calls in %s",memory_procedure_title(a,item.choice.entry))
            }
            r.y+=4; r.h-=4
            ui.draw_rect(ctx,r,ctx.style.colors[.BUTTON])
            memory_scope_text(ctx,fmt.tprintf("%s (%d)",label,item.count),r,.TITLE_TEXT,emphasis=true)
            continue
        }
        if !item.sized { item.size=memory_scope_size(a,item.choice); item.sized=true }
        ui_id(ctx,i); id:=ui.get_id(ctx,"scope choice"); ui.pop_id(ctx)
        if ui.button_pressed(ctx,id,r) {
            memory_scope_select(a,item,!ui.pressed_over(ctx,r) || ctx.left_clicks>=2)
        }
        ui.list_row_background(ctx,r,p.pick==item.choice,ctx.focus_id==id)
        cells:=memory_scope_columns({r.x,r.y,width,r.h})
        if s.projection.reach.scope==item.choice { ui.draw_icon(ctx,.CHECK,{r.x+4,r.y+6,16,16},ctx.style.colors[.ACCENT]) }
        title,place:=memory_scope_row_text(a,item.choice)
        memory_scope_text(ctx,title,{cells.title.x+indent,r.y,max(0,cells.title.w-indent),r.h},.TEXT)
        memory_scope_text(ctx,place,cells.place,.SECONDARY_TEXT)
        memory_scope_number(ctx,fmt.tprint(item.size.procedures),cells.procedures,.SECONDARY_TEXT)
        memory_scope_number(ctx,fmt.tprint(item.size.sites),cells.sites,.TEXT if item.size.sites>0 else .DISABLED_TEXT)
    }
}

// What the selected row would show, and the button that shows it.
memory_scope_footer :: proc(a:^Editor) {
    ctx:=&a.ui; s:=&a.cleanup_review.scope; p:=&s.picker
    row(ctx,SCOPE_FOOTER_HEIGHT); r:=ui.layout_next(ctx)
    ui.draw_surface(ctx,r,ctx.style.colors[.BORDER]); ui.draw_surface(ctx,{r.x+1,r.y+1,r.w-2,r.h-2},ctx.style.colors[.CHROME],2)
    picked:=p.pick.kind!=.Project; current:=picked && p.pick==s.projection.reach.scope
    button_w:=min(i32(160),r.w/3)
    ui.layout_set_next(ctx,{r.x+r.w-button_w-10,r.y+(r.h-32)/2,button_w,32},false)
    // Each button takes the other's place. The second press of a double-click
    // must not undo the first.
    repeated:=.LEFT in ctx.mouse_pressed_bits && ctx.left_clicks>=2
    if p.applying {
        if button(ctx,"Cancel") && !repeated { memory_scope_cancel(&a.cleanup_review) }
    } else {
        options:=ui.Options{.ALIGN_CENTER,.PRIMARY}
        if !picked || current { options+={.NO_INTERACT} }
        if .SUBMIT in ui.button(ctx,"Showing now" if current else "Show this scope",opt=options) && !repeated { p.applying=true }
    }

    lines:[3]string
    if picked {
        title,_:=memory_scope_row_text(a,p.pick)
        if p.pick.kind==.Package { lines[0]=fmt.tprintf("Procedures declared in %s",memory_list_place(a,p.pick.entry).pkg) }
        else { lines[0]=fmt.tprintf("%s and everything it calls",title) }
        size:=p.pick_size
        lines[1]=fmt.tprintf("Includes %d of %d procedures and %d of %d allocation sites",size.procedures,len(s.graph.procedures),size.sites,p.site_total)
        if size.uncertain>0 { lines[1]=fmt.tprintf("%s · %s may reach more",lines[1],memory_count(size.uncertain,"indirect call","indirect calls")) }
        lines[2]="Memory allocated elsewhere can also count when it passes through this code."
    } else {
        nouns:=[e.Memory_Scope_Kind]string{.Project="",.Entry="procedure",.Package="package",.Subtree="call"}
        lines[0]=fmt.tprintf("Select a %s to see what it includes",nouns[p.mode])
        lines[1]="Double-click one to show it right away."
    }
    text:=ui.Rect{r.x+6,r.y+6,max(0,r.w-button_w-26),21}
    for line,i in lines {
        if p.applying && i==1 {
            completed,total:=0,0
            if b:=s.build; b!=nil && !sync.atomic_load(&b.stop) { completed,total=sync.atomic_load(&b.progress.completed),sync.atomic_load(&b.progress.total) }
            text.h=32
            draw_job_progress(ctx,text,"Tracing memory through this scope…" if total>0 else "Finding memory that enters this scope…",completed,total)
            break
        }
        memory_scope_text(ctx,line,text,.TITLE_TEXT if i==0 else .TEXT if i==1 else .SECONDARY_TEXT,emphasis=i==0)
        text.y+=21
    }
}

memory_scope_picker_ui :: proc(a:^Editor) {
    ctx:=&a.ui; v:=&a.cleanup_review; s:=&v.scope; p:=&s.picker
    if !v.ready || !s.ready || v.catalog!=a.catalog { close_popup(a); return }
    // A rebuilt analysis starts with a new picker behind the open dialog.
    if p.mode==.Project { memory_scope_picker_open(a,s.projection.reach.scope.kind) }
    if ui.get_layout(ctx).body.h>=440 {
        row(ctx,20); ui.text(ctx,"The Map and Overview cover the whole project by default. Choose a scope to limit their counts, warnings and exports to part of the code.")
    }
    if memory_scope_current(a) { memory_scope_apply(a,{}); return }
    row(ctx,20); ui.caption(ctx,"Limit results to")
    memory_scope_cards(a)

    prompts:=[e.Memory_Scope_Kind]string{.Project="",.Entry="Search procedures by name, package or file",.Package="Search packages by name or folder",.Subtree="Search calls by text, calling procedure or file"}
    row(ctx,28); id:=ui.get_id(ctx,"Scope search"); box:=ui.layout_next(ctx)
    result:=ui.textbox_raw(ctx,p.search.bytes[:],&p.search.length,id,box,prompts[p.mode],leading_icon=.SEARCH)
    // The dialog opens with this field focused, which hides its placeholder.
    if ctx.focus_id==id && p.search.length==0 { ui.draw_control_text(ctx,prompts[p.mode],{box.x+box.h+4,box.y,max(0,box.w-box.h-4),box.h},.DISABLED_TEXT) }
    if p.focus_search { p.focus_search=false; ui.set_focus(ctx,id); ctx.focus_seen=true }
    if .CHANGE in result { p.rows_ready=false; p.reveal=true }
    if !p.rows_ready { memory_scope_build_rows(a) }
    if .SUBMIT in result && p.search.length>0 {
        // Enter selects the first match. Enter again applies it.
        for &item in p.rows { if item.heading==.None { memory_scope_select(a,&item,true); break } }
        ui.set_focus(ctx,id); ctx.focus_seen=true
    }
    memory_scope_list(a)
    memory_scope_footer(a)
}
