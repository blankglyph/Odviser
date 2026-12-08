package main

import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:slice"
import gfx "../desktop"
import e "../engine"

Profile_Stage :: enum { Prepare, Header, Explorer, Inspector, Source, Input, Canvas, Render, Present }
Ui_Profile :: struct {
    count,warmup:int,
    output,procedure:string,
    selected,active:bool,
    memory:bool,
    last_frame:f64,
    bench_first,bench_ready:i64,
    loading_frames:[dynamic]f64,
    clock:f64,
    frame:[9]f64,
    samples:[dynamic][9]f64,
    navigation:Navigation_Profile,
}
Profile_Stage_Result :: struct { name:string, mean_ms,p95_ms,max_ms:f64 }
Profile_Memory :: struct {
    cache_hit:bool,
    ready_ms,frame_p95_ms,frame_max_ms:f64,
    loading_frames,allocations,findings:int,
    process_peak_working_set_bytes:Maybe(u64),
}
Profile_Report :: struct { source:string, frames,files,declarations:int, cpu_mean_ms,cpu_p95_ms:f64, stages:[9]Profile_Stage_Result, memory:Maybe(Profile_Memory) }

profile_select :: proc(a:^Editor) {
    p:=&a.profile
    if p.count<=0 || p.selected || a.catalog==nil { return }
    if a.catalog.syntax_pending && (a.catalog.syntax_store==nil || p.procedure=="" && cleanup_tab_active(a)) { return }
    p.selected=true; p.warmup=30
    if p.memory {
        a.tabs.request={kind=.MemoryOverview}; service_editor_tab_request(a)
        p.last_frame=gfx.seconds()
        p.loading_frames=make([dynamic]f64,runtime.default_context().allocator)
        return
    }
    if p.procedure!="" {
        for &entry in a.catalog.entries { if entry.project_source && entry.kind==.Procedure && entry.name==p.procedure {
            a.preferred_view_mode=.VisualCode; a.view_mode=.VisualCode
            open_body(a,&entry); frame_graph(a,false); return
        } }
        fmt.eprintln("Profile procedure not found:",p.procedure); os.exit(2)
    }
}
profile_begin :: proc(a:^Editor) {
    p:=&a.profile; p.active=p.count>0 && p.selected && a.catalog!=nil
    if p.active { p.frame={}; p.clock=gfx.seconds() }
}
profile_mark :: proc(a:^Editor,stage:Profile_Stage) {
    p:=&a.profile; if !p.active { return }
    now:=gfx.seconds(); p.frame[int(stage)]=(now-p.clock)*1000; p.clock=now
}
profile_end :: proc(a:^Editor) -> bool {
    p:=&a.profile; if !p.active { return false }
    when e.MEMORY_BENCH { if p.bench_first==0 { p.bench_first=e.bench_now() } }
    if p.memory && p.last_frame!=0 {
        now:=gfx.seconds()
        append(&p.loading_frames,(now-p.last_frame)*1000)
        p.last_frame=now
        if !a.cleanup_review.ready { return false }
        when e.MEMORY_BENCH { p.bench_ready=e.bench_now() }
        p.last_frame=0
    }
    if p.warmup>0 { p.warmup-=1; return false }
    if p.navigation.procedure!="" { return profile_navigation_end(a) }
    if p.samples.allocator.procedure==nil { p.samples=make([dynamic][9]f64,runtime.default_context().allocator) }
    append(&p.samples,p.frame)
    if len(p.samples)<p.count { return false }
    report:=Profile_Report{source=a.root,frames=len(p.samples),files=a.catalog.file_count,declarations=len(a.catalog.entries)}
    if p.memory {
        frames:=p.loading_frames[:]; ready_ms:=f64(0)
        for ms in frames { ready_ms+=ms }
        slice.sort(frames)
        memory:=Profile_Memory{cache_hit=a.cleanup_review.cache_hit,ready_ms=ready_ms,frame_p95_ms=frames[int(f64(len(frames))*.95)],frame_max_ms=frames[len(frames)-1],
            loading_frames=len(frames),allocations=len(a.cleanup_review.overview.allocations),findings=len(a.cleanup_review.overview.warnings)}
        when ODIN_OS==.Windows { memory.process_peak_working_set_bytes=profile_peak_working_set() }
        when e.MEMORY_BENCH { e.bench_emit(a.catalog,&a.cleanup_review.index,&a.cleanup_review.overview,memory.cache_hit,p.bench_first,p.bench_ready,&a.cleanup_review.index_arena) }
        report.memory=memory
        fmt.println("Memory overview:",report.memory.?)
        delete(p.loading_frames); p.loading_frames=nil
    }
    totals:=make([dynamic]f64,context.temp_allocator)
    for stage in 0..<9 {
        values:=make([dynamic]f64,context.temp_allocator); sum:=f64(0)
        for sample in p.samples { append(&values,sample[stage]); sum+=sample[stage] }
        slice.sort(values[:]); report.stages[stage]={name=fmt.aprintf("%v",Profile_Stage(stage)),mean_ms=sum/f64(len(values)),p95_ms=values[min(len(values)-1,int(f64(len(values))*.95))],max_ms=values[len(values)-1]}
    }
    for sample in p.samples { total:=f64(0); for stage in 0..<8 { total+=sample[stage] }; append(&totals,total); report.cpu_mean_ms+=total }
    report.cpu_mean_ms/=f64(len(totals)); slice.sort(totals[:]); report.cpu_p95_ms=totals[min(len(totals)-1,int(f64(len(totals))*.95))]
    fmt.printf("UI profile: %d files, %d declarations, %d frames; CPU mean %.3f ms / p95 %.3f ms\n",report.files,report.declarations,report.frames,report.cpu_mean_ms,report.cpu_p95_ms)
    for result in report.stages { fmt.printf("  %s: mean %.3f ms / p95 %.3f ms\n",result.name,result.mean_ms,result.p95_ms) }
    write_ui_profile(a,report)
    return true
}

write_ui_profile :: proc(a:^Editor,report:$T) {
    p:=&a.profile
    if p.output!="" {
        data,err:=json.marshal(report,{pretty=true})
        if err!=nil { fmt.eprintln("Cannot encode UI profile"); os.exit(2) }
        if failure:=write_diagnostic(a,p.output,data); failure!="" { fmt.eprintln(p.output,failure); os.exit(2) }
    }
}
