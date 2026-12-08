package main

import "core:encoding/json"
import "core:fmt"
import "core:strings"

// Fenced blocks keep Odin source, user reasons and build defines literal,
// including input that contains Markdown fences of its own.
memory_report_block :: proc(b:^strings.Builder,value:string) {
    run,longest:=0,2
    for c in value { if c=='~' { run+=1; longest=max(longest,run) } else { run=0 } }
    fence:=strings.repeat("~",longest+1,context.temp_allocator)
    fmt.sbprintf(b,"\n%s\n%s\n%s\n\n",fence,value,fence)
}
memory_report_site_link :: proc(id:int)->string {
    return fmt.tprintf("[Site %d](#site-%d)",id,id) if id>0 else "unresolved"
}
memory_report_markdown :: proc(r:^Memory_Report)->string {
    b:=strings.builder_make(context.allocator)
    fmt.sbprintf(&b,"# Odviser memory overview\n\nTarget **%s** · include tests **%v** · export **%v**\n",r.target,r.include_tests,r.scope)
    memory_report_block(&b,r.analysis_scope)
    memory_report_block(&b,r.source_root)
    if r.scope!=.Overview {
        fmt.sbprintf(&b,"Section **%v** · grouping **%v** · level **%v** · intentional only **%v**\n",r.section,r.group,r.level,r.intentional_only)
        if r.search!="" { memory_report_block(&b,r.search) }
    }
    if r.selected_step>=0 { fmt.sbprintf(&b,"\nSelected evidence step %d (one-based).\n",r.selected_step+1) }
    strings.write_string(&b,"\n## Build configuration\n")
    config,_:=json.marshal(r.configuration,{pretty=true}); memory_report_block(&b,string(config))
    strings.write_string(&b,"## Analysis limits\n")
    limits,_:=json.marshal(r.limits,{pretty=true}); memory_report_block(&b,string(limits))
    if r.review_error!="" { memory_report_block(&b,r.review_error) }
    if len(r.allocator_lifetimes)>0 {
        strings.write_string(&b,"\n## Allocator lifetimes\n\n| Allocator lifetime | Evidence on the selected path | Outcomes in this report |\n| --- | --- | ---: |\n")
        for group in r.allocator_lifetimes { fmt.sbprintf(&b,"| %s | %s | %d |\n",group.group,group.evidence,group.outcomes) }
    }
    for row in r.rows {
        fmt.sbprintf(&b,"\n## %v · row %d\n",row.section,row.item)
        memory_report_block(&b,fmt.tprintf("%s\n%s",row.title,row.detail))
        if row.disposition!="" {
            fmt.sbprintf(&b,"**%s** · %s · %s\n",row.disposition,row.kind,row.level)
            memory_report_block(&b,row.fingerprint)
            if row.reason!="" { memory_report_block(&b,row.reason) }
        }
        for fact in row.facts {
            fmt.sbprintf(&b,"\n%s\n",memory_report_site_link(fact.site))
            memory_report_block(&b,fact.label)
            for id in fact.paths { fmt.sbprintf(&b,"- [Evidence %d](#evidence-%d)\n",id,id) }
        }
        for id in row.paths { fmt.sbprintf(&b,"- [Evidence %d](#evidence-%d)\n",id,id) }
    }
    strings.write_string(&b,"\n## Evidence paths\n")
    for p,i in r.paths {
        fmt.sbprintf(&b,"\n### Evidence %d\n\n%v %d (%d) · %s · possible **%v** · stop **%s** · %d search operations\n",i+1,p.query.kind,p.query.index,p.query.outcome,p.fate,p.possible,p.stop,p.work)
        fmt.sbprintf(&b,"\n- Allocation %d · %s\n- Caller %d · %s\n- Allocator %d · %s\n",p.allocation_id,memory_report_site_link(p.allocation_site),p.caller_id,memory_report_site_link(p.caller_site),p.allocator_id,memory_report_site_link(p.allocator_site))
        for site in p.caller_chain { fmt.sbprintf(&b,"- Enclosing call · %s\n",memory_report_site_link(site)) }
        memory_report_block(&b,p.allocator)
        if p.allocator_lifetime!="" {
            fmt.sbprintf(&b,"Allocator lifetime evidence · %s",p.allocator_lifetime)
            if p.reset_site>0 { fmt.sbprintf(&b," · %s",memory_report_site_link(p.reset_site)) }
            strings.write_byte(&b,'\n')
        }
        if p.result_binding!="" { memory_report_block(&b,fmt.tprintf("Caller result · %s",p.result_binding)) }
        fmt.sbprintf(&b,"Assessment · %s\n",p.assessment)
        if p.outcome_limited { strings.write_string(&b,"The analyzer reached the search limit for this outcome.\n") }
        if p.ordering_limited { strings.write_string(&b,"Call ordering is partial for this allocation instance.\n") }
        if p.ownership!="" { memory_report_block(&b,p.ownership) }
        memory_report_block(&b,p.path_scope)
        if p.last_supported_site>0 { fmt.sbprintf(&b,"Last supported step · %s\n",memory_report_site_link(p.last_supported_site)) }
        if p.uncertainty!="" { memory_report_block(&b,p.uncertainty) }
        for step,j in p.steps {
            fmt.sbprintf(&b,"%d. %s · %s",j+1,step.kind,memory_report_site_link(step.site))
            if step.caller>0 { fmt.sbprintf(&b," · caller %s",memory_report_site_link(step.caller)) }
            strings.write_byte(&b,'\n')
        }
    }
    strings.write_string(&b,"\n## Source sites\n")
    for s,i in r.sites {
        fmt.sbprintf(&b,"\n### Site %d\n",i+1)
        memory_report_block(&b,fmt.tprintf("%s:%d:%d · %s\n%s\n%s",s.file,s.line,s.column,s.procedure,s.label,s.expression))
        if s.condition!="" { memory_report_block(&b,fmt.tprintf("Condition · %s",s.condition)) }
        if s.iteration!="" { memory_report_block(&b,s.iteration) }
        if s.deferred { strings.write_string(&b,"Deferred at scope exit.\n") }
    }
    if runtime,ok:=r.runtime_observations.?; ok { tracking_report_markdown(&b,&runtime) }
    if len(r.previous_reviews)>0 {
        strings.write_string(&b,"\n## Previous reviews without an exact current match\n")
        for d in r.previous_reviews {
            memory_report_block(&b,fmt.tprintf("%s\n%s:%d · %s\n%s\n%s",d.title,d.file,d.original_line,d.procedure,d.reason,d.fingerprint))
        }
    }
    return strings.to_string(b)
}
