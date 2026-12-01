package main

import "core:fmt"
import "core:strings"
import trace "../tracking"
import e "../engine"

Tracking_Report :: struct {
    run,tracker,checkpoint,target:string, defines:[]string,
    total_records:int,
    observations:[dynamic]struct {
        record_number,site:int,
        observation:trace.Record,
        compiled_sha256,match,static_comparison:string,
    },
}

tracking_report :: proc(b:^Memory_Report_Builder) {
    state:=&b.a.cleanup_review.tracking
    o:=state.overlay
    if o==nil { return }
    s:=&o.snapshot
    result:=Tracking_Report{run=s.run,tracker=s.tracker,checkpoint=s.checkpoint,target=s.target,defines=s.defines,total_records=len(s.records)}
    // Filter by the source spans that this static report actually visited.
    // A run has no call stack that would identify an individual caller outcome.
    shown:=make(map[e.Source_Location]bool)
    if b.scope!=.Overview { for site in b.site_ids { shown[site.source]=true } }
    for group in o.groups {
        if b.scope!=.Overview && (group.match!="Matched" || !shown[group.site.source]) { continue }
        site:=report_site(b,group.site)
        for i in group.records {
            r:=s.records[i]
            append(&result.observations,{i+1,site,r,s.sources[r.file],group.match,group.comparison})
        }
    }
    b.runtime_observations=result
}

tracking_report_markdown :: proc(b:^strings.Builder,r:^Tracking_Report) {
    strings.write_string(b,"\n## Runtime observations\n")
    memory_report_block(b,fmt.tprintf("Run %s · %s\nCheckpoint: %s\nTarget: %s\nDefines: %v\n%d of %d snapshot records in this report",
                        r.run,r.tracker,r.checkpoint,r.target,r.defines,len(r.observations),r.total_records))
    strings.write_string(b,"Snapshots identify source sites. Execution coverage and caller identity are unknown.\n")
    for item in r.observations {
        o:=item.observation
        fmt.sbprintf(b,"\n### Runtime record %d\n",item.record_number)
        if item.site>0 { fmt.sbprintf(b,"%s\n",memory_report_site_link(item.site)) }
        memory_report_block(b,fmt.tprintf("%s · %s\n%s:%d:%d · %s\n%s\n%s\n%s",tracking_kind(o.kind),o.pointer,o.file,o.line,o.column,o.procedure,item.compiled_sha256,item.match,item.static_comparison))
        if o.kind=="outstanding" { memory_report_block(b,fmt.tprintf("%d bytes · alignment %d · %s · %s",o.size,o.alignment,o.mode,o.err)) }
    }
}
