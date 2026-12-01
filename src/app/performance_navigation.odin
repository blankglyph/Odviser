package main

import "base:runtime"
import "core:fmt"
import "core:os"
import e "../engine"
import gfx "../desktop"

Navigation_Profile_Action :: enum { Open_Source, Return_From_Source, Switch_To_Source, Close_Source, Open_Procedure, Return_From_Procedure, Switch_To_Procedure, Close_Procedure }
Navigation_Profile_Work :: enum { Source_Open, Source_Measure, Source_Outline, Source_Links, Body_Projection, Saved_Layout }
Navigation_Profile_Sample :: struct {
    action:Navigation_Profile_Action,
    cycle:int,
    dispatch_ms,first_frame_cpu_ms,to_first_present_ms:f64,
    frame_stages_ms:[Profile_Stage]f64,
    work_ms:[Navigation_Profile_Work]f64,
    nodes,links:int,
}
Navigation_Profile :: struct {
    procedure:string,
    site:e.Cleanup_Site,
    overview_tab,source_tab,procedure_tab,settle:int,
    started:f64,
    just_dispatched:bool,
    sample:Navigation_Profile_Sample,
    samples:[dynamic]Navigation_Profile_Sample,
}
Navigation_Profile_Report :: struct {
    source,procedure,file,site:string,
    line,files,declarations,cycles:int,
    memory_cache_hit:bool,
    samples:[]Navigation_Profile_Sample,
}

profile_navigation_select :: proc(a:^Editor) {
    n:=&a.profile.navigation
    v:=&a.cleanup_review
    for procedure,i in v.overview.procedures {
        entry:=&a.catalog.entries[procedure.entry]
        if !entry.project_source || entry.body==nil || entry.name!=n.procedure { continue }
        for allocation in procedure.allocations {
            if len(v.overview.allocations[allocation].outcomes)==0 { continue }
            n.site=v.index.allocations[allocation].site
            n.overview_tab=a.tabs.active
            n.samples=make([dynamic]Navigation_Profile_Sample,runtime.heap_allocator())
            delete(a.profile.loading_frames); a.profile.loading_frames=nil
            v.page=.Overview
            memory_switch_list(v,.Procedures)
            memory_overview_select(v,i)
            v.site=n.site; v.has_site=true; v.subject={.Allocation,allocation}
            v.path_choice={true,{.Outcome,allocation,0}}; v.path_step= -1
            return
        }
    }
    fmt.eprintln("No allocation in project procedure for navigation profile:",n.procedure)
    os.exit(2)
}

profile_navigation_dispatch :: proc(a:^Editor) -> f64 {
    p:=&a.profile; n:=&p.navigation
    if n.procedure=="" || !p.active || p.warmup>0 || !a.cleanup_review.ready || n.started!=0 { return 0 }
    if n.samples.allocator.procedure==nil {
        profile_navigation_select(a)
        n.settle=3
    }
    if n.settle>0 { n.settle-=1; return 0 }
    actions:=len(Navigation_Profile_Action)
    action:=Navigation_Profile_Action(len(n.samples)%actions)
    n.sample={action=action,cycle=len(n.samples)/actions+1}
    n.started=gfx.seconds(); n.just_dispatched=true
    a.tabs.request={kind=.Select,index=n.overview_tab}
    switch action {
    case .Open_Source: request_memory_site(a,n.site,.Source)
    case .Open_Procedure: request_memory_site(a,n.site,.VisualCode)
    case .Return_From_Source,.Return_From_Procedure:
    case .Switch_To_Source: a.tabs.request.index=n.source_tab
    case .Switch_To_Procedure: a.tabs.request.index=n.procedure_tab
    case .Close_Source: a.tabs.request={kind=.Close,index=n.source_tab}
    case .Close_Procedure: a.tabs.request={kind=.Close,index=n.procedure_tab}
    }
    return n.started
}

profile_navigation_end :: proc(a:^Editor) -> bool {
    p:=&a.profile; n:=&p.navigation
    if n.started==0 { return false }
    if n.just_dispatched { n.just_dispatched=false; return false }
    sample:=&n.sample
    sample.to_first_present_ms=(p.clock-n.started)*1000
    for stage in Profile_Stage {
        sample.frame_stages_ms[stage]=p.frame[int(stage)]
        if stage!=.Present { sample.first_frame_cpu_ms+=sample.frame_stages_ms[stage] }
    }
    ok:=false
    switch sample.action {
    case .Open_Source,.Switch_To_Source:
        if sample.action==.Open_Source { n.source_tab=a.tabs.active }
        ok=!cleanup_tab_active(a) && a.view_mode==.Source && a.source_view_content.file==n.site.source.file && a.source_view_target_line==n.site.source.line
    case .Open_Procedure,.Switch_To_Procedure:
        if sample.action==.Open_Procedure { n.procedure_tab=a.tabs.active }
        node:=e.node_by_id(&a.view,a.selected)
        ok=a.viewing && a.view_mode==.VisualCode && a.body_source==a.catalog.entries[n.site.entry].source && node!=nil &&
            node.source.file==n.site.source.file && node.source.offset<=n.site.source.offset && node.source.end_offset>=n.site.source.end_offset
        sample.nodes=len(a.view.nodes); sample.links=len(a.view.links)
    case .Return_From_Source,.Return_From_Procedure,.Close_Source,.Close_Procedure:
        ok=cleanup_tab_active(a) && a.cleanup_review.has_site && a.cleanup_review.site.source==n.site.source
    }
    if !ok { fmt.eprintln("Unexpected destination in navigation profile:",sample.action,a.status); os.exit(2) }
    append(&n.samples,sample^)
    n.started=0; n.settle=2
    if len(n.samples)<p.count*len(Navigation_Profile_Action) { return false }
    fmt.printf("Memory navigation: %s:%d (%s), %d cycles, %d indexed files\n",n.site.source.file,n.site.source.line,n.procedure,p.count,a.catalog.file_count)
    write_ui_profile(a,Navigation_Profile_Report{source=a.root,procedure=n.procedure,file=n.site.source.file,site=n.site.text,
        line=n.site.source.line,files=a.catalog.file_count,declarations=len(a.catalog.entries),cycles=p.count,
        memory_cache_hit=a.cleanup_review.cache_hit,samples=n.samples[:]})
    return true
}

profile_navigation_work_start :: proc(a:^Editor) -> f64 {
    return gfx.seconds() if a.profile.navigation.started!=0 else 0
}

profile_navigation_work_end :: proc(a:^Editor,work:Navigation_Profile_Work,started:f64) {
    if started!=0 { a.profile.navigation.sample.work_ms[work]+=(gfx.seconds()-started)*1000 }
}
