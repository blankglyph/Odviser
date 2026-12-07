package main

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"
import "core:thread"
import "core:time"
import e "../engine"
import gfx "../desktop"
import ui "../ui"

await_memory_review :: proc(a:^Editor) {
    prepare_cleanup_review(a)
    for job:=a.cleanup_review.pending; job!=nil; job=a.cleanup_review.pending {
        for !thread.is_done(job.worker) { time.sleep(time.Millisecond) }
        prepare_cleanup_review(a)
    }
}

@test
memory_overview_build_publishes_only_the_requested_review :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_selectors",ready=false); defer path_test_close(a)
    a.memory_preload_disabled=true
    v:=&a.cleanup_review
    ui.begin(&a.ui); cleanup_review_ui(a,1440,920); ui.end(&a.ui)
    if !testing.expect(t,v.pending!=nil && !v.ready && len(v.overview.allocations)==0) { return }
    a.include_tests=true
    await_memory_review(a)
    if !testing.expect(t,v.ready && v.tests && v.pending==nil) { return }
    // One file returns State.Ready with no imports. Its neighbor uses an
    // imported allocator primitive and should retain its source and fate.
    if !testing.expect_value(t,len(v.index.allocations),2) { return }
    for allocation in v.overview.allocations { testing.expect(t,allocation.fate==.Released) }
    generation:=v.generation
    prepare_cleanup_review(a)
    testing.expect(t,v.generation==generation && v.pending==nil)
    a.include_tests=false; prepare_cleanup_review(a)
    a.tabs.request={kind=.New}; service_editor_tab_request(a)
    testing.expect(t,!cleanup_tab_active(a) && v.pending!=nil)
    a.tabs.request={kind=.Close,index=0}; service_editor_tab_request(a)
    if !testing.expect(t,v.pending!=nil && !v.ready) { return }
    for !thread.is_done(v.pending.worker) { time.sleep(time.Millisecond) }
    reap_cleanup_review(v)
    testing.expect(t,!v.ready && v.pending==nil && len(v.index.allocations)==0)
    a.tabs.request={kind=.MemoryOverview}; service_editor_tab_request(a)
    await_memory_review(a)
    testing.expect(t,v.ready && !v.tests && v.generation>generation && len(v.index.allocations)==1)
    if len(v.index.allocations)==1 {
        testing.expect_value(t,a.catalog.entries[v.index.allocations[0].site.entry].name,"copy_and_release")
    }
}

@test
memory_overview_explains_descriptor_and_backing :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    catalog:=e.build_catalog(e.absolute_path("tests/fixtures/memory_descriptors"),&e.Config{odin_root=ODIN_ROOT})
    a:=new(Editor); a.catalog=&catalog; a.right_width=900
    ui.init(&a.ui,nil,nil); defer ui.destroy(&a.ui)
    a.ui.text_width=proc(_:ui.Font,s:string)->i32 { return i32(len(s))*7 }; a.ui.text_height=proc(_:ui.Font)->i32 { return 16 }
    await_memory_review(a); defer clear_cleanup_review(&a.cleanup_review)
    v:=&a.cleanup_review
    rendered :: proc(a:^Editor) -> string {
        parts: [dynamic]string
        for cmd in a.ui.commands { if text,ok:=cmd.variant.(ui.Command_Text); ok { append(&parts,text.str) } }
        return strings.join(parts[:]," ")
    }
    checked:=0
    for w,i in v.overview.warnings {
        name:=catalog.entries[w.site.entry].name
        if w.kind!=.Use_After_Free || name!="write_element" && name!="free_descriptor" { continue }
        v.overview_section=.Warnings; memory_overview_select(v,i)
        ui.begin(&a.ui); memory_details_panel(a,{0,0,1500,900}); ui.end(&a.ui)
        details:=rendered(a)
        testing.expect(t,strings.contains(details,"Released here"))
        testing.expect_value(t,strings.contains(details,"released array storage"),name=="write_element")
        checked+=1
    }
    for release in v.index.releases {
        if catalog.entries[release.site.entry].name!="clear_alias" { continue }
        v.site=release.site; v.has_site=true; v.page=.Overview
        ui.begin(&a.ui); cleanup_evidence_inspector(a,2000,1000); ui.end(&a.ui)
        evidence:=rendered(a)
        testing.expect(t,strings.contains(evidence,"delete(buffer^)"))
        testing.expect(t,strings.contains(evidence,"frees the array’s backing storage"))
        testing.expect(t,strings.contains(evidence,"Assigning nil writes to the still-live descriptor"))
        checked+=1
    }
    testing.expect_value(t,checked,3)
}

memory_overview_click_text :: proc(a:^Editor,draw:proc(a:^Editor),needle:string,exact:=false) -> bool {
    target:ui.Vec2
    for frame in 0..<2 {
        if frame==1 {
            if target.x==0 { return false }
            ui.input_mouse_down(&a.ui,target.x,target.y,.LEFT); ui.input_mouse_up(&a.ui,target.x,target.y,.LEFT)
        }
        ui.begin(&a.ui); draw(a); ui.end(&a.ui)
        if frame==0 { for command in a.ui.commands { if text,ok:=command.variant.(ui.Command_Text); ok && (text.str==needle if exact else strings.contains(text.str,needle)) { target={text.pos[0]+4,text.pos[1]+4}; break } } }
    }
    return true
}

@test
memory_overview_displays_aliased_allocator_source :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    catalog:=e.build_catalog(e.absolute_path("tests/fixtures/memory_type_identity"),&e.Config{odin_root=ODIN_ROOT})
    a:=new(Editor); a.catalog=&catalog
    ui.init(&a.ui,nil,nil); defer ui.destroy(&a.ui)
    a.ui.text_width=proc(_:ui.Font,s:string)->i32 { return i32(len(s))*7 }; a.ui.text_height=proc(_:ui.Font)->i32 { return 16 }
    await_memory_review(a); defer clear_cleanup_review(&a.cleanup_review)
    v:=&a.cleanup_review
    v.overview_section=.Procedures
    displayed:=0
    for p,i in v.overview.procedures {
        name:=catalog.entries[p.entry].name
        if name!="direct" && name!="through_alias" { continue }
        memory_overview_select(v,i)
        ui.begin(&a.ui); memory_details_panel(a,{0,0,1400,1300}); ui.end(&a.ui)
        for cmd in a.ui.commands {
            if label,ok:=cmd.variant.(ui.Command_Text); ok && label.str=="new   ·   Caller-supplied allocator · compare.pool" {
                displayed+=1; break
            }
        }
    }
    testing.expect_value(t,displayed,2)
}

@test
memory_overview_displays_caller_allocator_contract :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    catalog:=e.build_catalog(e.absolute_path("tests/fixtures/allocator_sources"),&e.Config{odin_root=ODIN_ROOT})
    a:=new(Editor); a.catalog=&catalog
    ui.init(&a.ui,nil,nil); defer ui.destroy(&a.ui)
    a.ui.text_width=proc(_:ui.Font,s:string)->i32 { return i32(len(s))*7 }; a.ui.text_height=proc(_:ui.Font)->i32 { return 16 }
    await_memory_review(a); defer clear_cleanup_review(&a.cleanup_review)
    v:=&a.cleanup_review; label:="Caller-supplied allocator · unindexed.source · defaults to context.allocator"
    ui.begin(&a.ui); v.overview_section=.Allocators; memory_overview_panel(a,{0,0,1400,1300}); ui.end(&a.ui)
    has_text :: proc(a:^Editor,want:string) -> bool {
        for cmd in a.ui.commands { if txt,ok:=cmd.variant.(ui.Command_Text); ok && txt.str==want { return true } }
        return false
    }
    testing.expect(t,has_text(a,label))
    v.overview_section=.Procedures
    for p,i in v.overview.procedures {
        if catalog.entries[p.entry].name!="leaf" { continue }
        memory_overview_select(v,i)
        ui.begin(&a.ui); memory_details_panel(a,{0,0,1400,1300}); ui.end(&a.ui)
        testing.expect(t,has_text(a,fmt.tprintf("new   ·   %s",label)))
        return
    }
    testing.expect(t,false,"Missing allocation procedure")
}

@test
memory_overview_shows_call_fates_in_each_section :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    catalog:=e.build_catalog(e.absolute_path("tests/fixtures/memory_call_fates"),&e.Config{odin_root=ODIN_ROOT})
    a:=new(Editor); a.catalog=&catalog
    ui.init(&a.ui,nil,nil); defer ui.destroy(&a.ui)
    a.ui.text_width=proc(_:ui.Font,s:string)->i32 { return i32(len(s))*7 }; a.ui.text_height=proc(_:ui.Font)->i32 { return 16 }
    await_memory_review(a); defer clear_cleanup_review(&a.cleanup_review)
    v:=&a.cleanup_review; v.overview_section=.Allocators
    rendered :: proc(a:^Editor) -> map[string]string {
        ui.begin(&a.ui); memory_details_panel(a,{0,0,1200,2400}); ui.end(&a.ui)
        rows:=make(map[string]string); heading:=""
        for command in a.ui.commands {
            if label,ok:=command.variant.(ui.Command_Text); ok {
                if strings.has_prefix(label.str,"Allocations: ") || strings.has_prefix(label.str,"Calls: ") {
                    heading=label.str[:strings.last_index(label.str," (")]
                }
                rows[label.str]=heading
            }
        }
        return rows
    }
    checked:=0
    for g,i in v.overview.allocators {
        if g.kind!=.Context && g.kind!=.Temp { continue }
        memory_overview_select(v,i); rows:=rendered(a)
        if g.kind==.Context {
            testing.expect_value(t,rows["heap   ·   new in using_allocator"],"Calls: No release traced")
            for label in rows { testing.expect(t,!strings.has_prefix(label,"Allocations: Temp-managed")) }
        } else {
            testing.expect_value(t,rows["scratch   ·   new in using_allocator"],"Calls: Temp-managed")
            for label in rows { testing.expect(t,!strings.has_prefix(label,"Allocations: No release traced")) }
        }
        checked+=1
    }
    v.overview_section=.Procedures
    for p,i in v.overview.procedures {
        if c:=catalog.entries[p.entry].name; c!="two_callers" && c!="remember" { continue }
        memory_overview_select(v,i); rows:=rendered(a)
        testing.expect_value(t,rows["freed   ·   strings.clone in remember"],"Calls: Released")
        testing.expect_value(t,rows["leaked   ·   strings.clone in remember"],"Calls: No release traced")
        checked+=1
    }
    v.overview_section=.Owners
    for owner,i in v.overview.owners {
        if owner.label!="Holder.data" { continue }
        memory_overview_select(v,i); rows:=rendered(a)
        testing.expect(t,"Context memory stored without a release (1)" in rows)
        testing.expect(t,strings.contains(memory_owner_detail(&v.overview,owner),"Holds temp memory"))
        testing.expect(t,strings.contains(memory_owner_detail(&v.overview,owner),"No release found for the stored context allocator memory"))
        checked+=1
    }
    v.overview_section=.Warnings
    for w,i in v.overview.warnings {
        if w.kind!=.Unreleased || w.site.label!="leaked" { continue }
        memory_overview_select(v,i); rows:=rendered(a)
        testing.expect(t,"leaked" in rows && "strings.clone" in rows && "freed" not_in rows)
        checked+=1
    }
    testing.expect_value(t,checked,6)
}

@test
memory_overview_displays_each_field_write_under_its_own_fate :: proc(t: ^testing.T) {
    arena: mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    context.allocator = mem.dynamic_arena_allocator(&arena)
    catalog := e.build_catalog(e.absolute_path("tests/fixtures/memory_fields"), &e.Config{odin_root=ODIN_ROOT})
    a := new(Editor)
    a.catalog = &catalog
    ui.init(&a.ui,nil,nil)
    defer ui.destroy(&a.ui)
    a.ui.text_width=proc(_:ui.Font,s:string)->i32 { return i32(len(s))*7 }
    a.ui.text_height=proc(_:ui.Font)->i32 { return 16 }
    await_memory_review(a)
    v := &a.cleanup_review
    defer clear_cleanup_review(v)
    v.overview_section = .Procedures
    for p,i in v.overview.procedures {
        if catalog.entries[p.entry].name=="reassigned_field" { v.item=i; break }
    }
    if !testing.expect(t,v.item>=0) { return }
    ui.begin(&a.ui)
    memory_details_panel(a,{0,0,1000,800})
    ui.end(&a.ui)
    group: string
    shown := make(map[string]string)
    for command in a.ui.commands {
        if label,ok:=command.variant.(ui.Command_Text); ok {
            if strings.has_prefix(label.str,"Allocations: ") { group=label.str }
            if strings.has_prefix(group,"Allocations: ") && strings.contains(label.str,"fields.odin:") { shown[label.str]=group }
            if strings.has_prefix(label.str,"Releases (") { group="" }
        }
    }
    testing.expect_value(t,len(shown),2)
    for i in v.overview.procedures[v.item].allocations {
        site:=v.index.allocations[i].site
        want:="Allocations: No release traced (1)" if strings.contains(site.text,"overwritten") else "Allocations: Released (1)"
        testing.expect_value(t,shown[memory_site_place(a,site)],want)
    }
}

@test
memory_overview_shows_only_the_owner_release_and_separates_map_fates :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    catalog:=e.build_catalog(e.absolute_path("tests/fixtures/memory_owners_maps"),&e.Config{odin_root=ODIN_ROOT})
    a:=new(Editor); a.catalog=&catalog
    ui.init(&a.ui,nil,nil); defer ui.destroy(&a.ui)
    a.ui.text_width=proc(_:ui.Font,s:string)->i32 { return i32(len(s))*7 }
    a.ui.text_height=proc(_:ui.Font)->i32 { return 16 }
    await_memory_review(a); defer clear_cleanup_review(&a.cleanup_review)
    v:=&a.cleanup_review
    v.overview_section=.Owners
    owners_drawn:=0
    for owner,i in v.overview.owners {
        if owner.label!="Holder.kept" && owner.label!="Holder.both" { continue }
        owners_drawn+=1
        v.item=i
        ui.begin(&a.ui); memory_details_panel(a,{0,0,1000,800}); ui.end(&a.ui)
        labels:=make(map[string]bool)
        for command in a.ui.commands { if label,ok:=command.variant.(ui.Command_Text); ok { labels[label.str]=true } }
        partial:=owner.label=="Holder.both"
        testing.expect_value(t,labels["Releases (1)"],partial)
        testing.expect_value(t,labels["held.both.text"],partial)
        testing.expect(t,!labels["unrelated.text"])
        found_status:=false
        status:="Release found for only some of the stored memory" if partial else "No release found for the stored context allocator memory"
        for label in labels { if strings.has_prefix(label,status) { found_status=true } }
        testing.expect(t,found_status)
    }
    testing.expect_value(t,owners_drawn,2)
    v.overview_section=.Procedures
    shown:=make(map[string]string)
    for p,i in v.overview.procedures {
        if catalog.entries[p.entry].name!="keys_only" { continue }
        v.item=i
        ui.begin(&a.ui); memory_details_panel(a,{0,0,1000,800}); ui.end(&a.ui)
        group:=""
        for command in a.ui.commands {
            if label,ok:=command.variant.(ui.Command_Text); ok {
                if strings.has_prefix(label.str,"Allocations: ") { group=label.str; continue }
                if strings.has_prefix(label.str,"Releases (") { break }
                if group!="" { shown[label.str]=group }
            }
        }
    }
    testing.expect_value(t,shown["k"],"Allocations: Released (1)")
    testing.expect_value(t,shown["v"],"Allocations: No release traced (2)")
    testing.expect_value(t,shown["m"],"Allocations: No release traced (2)")
}

@test
memory_review_displays_indirect_reset_sites_and_callback_fates :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    catalog:=e.build_catalog(e.absolute_path("tests/fixtures/memory_indirect"),&e.Config{odin_root=ODIN_ROOT})
    a:=new(Editor); a.catalog=&catalog
    ui.init(&a.ui,nil,nil); defer ui.destroy(&a.ui)
    a.ui.text_width=proc(_:ui.Font,s:string)->i32 { return i32(len(s))*7 }
    a.ui.text_height=proc(_:ui.Font)->i32 { return 16 }
    await_memory_review(a); defer clear_cleanup_review(&a.cleanup_review)
    v:=&a.cleanup_review
    v.page=.Resets
    checked:=0
    for reset,i in v.index.resets {
        name:=catalog.entries[reset.site.entry].name
        if name!="call_through_guard" && name!="clear_alloc" { continue }
        select_cleanup_reset(v,i)
        ui.begin(&a.ui); cleanup_result_panel(a,{0,0,1000,800}); ui.end(&a.ui)
        labels:=make(map[string]bool)
        for command in a.ui.commands { if label,ok:=command.variant.(ui.Command_Text); ok { labels[label.str]=true } }
        if name=="clear_alloc" {
            testing.expect(t,labels["p"] && labels["Possible reads after the caller returns from cleanup"] && !labels["later"])
        } else {
            testing.expect(t,labels["left"] && labels["right"] && !labels["other"])
        }
        checked+=1
    }
    v.page=.Overview; v.overview_section=.Procedures
    for p,i in v.overview.procedures {
        if catalog.entries[p.entry].name!="known_registration" { continue }
        v.item=i
        ui.begin(&a.ui); memory_details_panel(a,{0,0,1000,800}); ui.end(&a.ui)
        by_label:=make(map[string]string); group:=""
        for command in a.ui.commands {
            if label,ok:=command.variant.(ui.Command_Text); ok {
                if strings.has_prefix(label.str,"Allocations: ") { group=label.str }
                else if group!="" { by_label[label.str]=group }
            }
        }
        testing.expect_value(t,by_label["cookie"],"Allocations: Released (2)")
        testing.expect_value(t,by_label["job"],"Allocations: Released (2)")
        testing.expect_value(t,by_label["unrelated"],"Allocations: Passed to code outside the analysis (1)")
        checked+=1
    }
    testing.expect_value(t,checked,3)
}

@test
memory_overview_shows_direct_arena_and_worker_temp :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    catalog:=e.build_catalog(e.absolute_path("tests/fixtures/memory_context"),&e.Config{odin_root=ODIN_ROOT})
    a:=new(Editor); a.catalog=&catalog
    ui.init(&a.ui,nil,nil); defer ui.destroy(&a.ui)
    a.ui.text_width=proc(_:ui.Font,s:string)->i32 { return i32(len(s))*7 }; a.ui.text_height=proc(_:ui.Font)->i32 { return 16 }
    await_memory_review(a); defer clear_cleanup_review(&a.cleanup_review)
    v:=&a.cleanup_review; v.overview_section=.Allocators
    draw:=proc(a:^Editor) {
        memory_overview_panel(a,gfx.Rectangle{0,0,1000,800})
        memory_details_panel(a,gfx.Rectangle{0,800,1000,550})
    }
    for label in ([]string{"bytes · memory_context.direct_only","worker temp (started by spawner","context.temp_allocator   (thread-local temp arena)"}) {
        if !testing.expect(t,memory_overview_click_text(a,draw,label)) { continue }
        ui.begin(&a.ui); memory_details_panel(a,{0,0,1000,800}); ui.end(&a.ui)
        labels:=make(map[string]bool)
        for command in a.ui.commands { if c,ok:=command.variant.(ui.Command_Text); ok { labels[c.str]=true } }
        switch label {
        case "bytes · memory_context.direct_only": testing.expect(t,labels["data"] && labels["Allocations: Arena-managed (1)"] && !labels["kept"])
        case "worker temp (started by spawner": testing.expect(t,labels["child_temp"] && !labels["parent_temp"])
        case: testing.expect(t,labels["parent_temp"] && !labels["child_temp"])
        }
    }
}

@test
memory_overview_displays_supported_and_rejected_frees :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    catalog:=e.build_catalog(e.absolute_path("tests/fixtures/memory_individual/project"),&e.Config{odin_root=ODIN_ROOT})
    a:=new(Editor); a.catalog=&catalog
    ui.init(&a.ui,nil,nil); defer ui.destroy(&a.ui)
    a.ui.text_width=proc(_:ui.Font,s:string)->i32 { return i32(len(s))*7 }; a.ui.text_height=proc(_:ui.Font)->i32 { return 16 }
    await_memory_review(a); defer clear_cleanup_review(&a.cleanup_review)
    v:=&a.cleanup_review; v.overview_section=.Procedures
    checked:=0
    for p,i in v.overview.procedures {
        name:=catalog.entries[p.entry].name
        if name!="buddy_example" && name!="arena_noop" && name!="scanner_storage" && name!="allocator_choice" { continue }
        v.item=i
        ui.begin(&a.ui); memory_details_panel(a,{0,0,1100,800}); ui.end(&a.ui)
        labels:=make(map[string]bool)
        for cmd in a.ui.commands { if label,ok:=cmd.variant.(ui.Command_Text); ok { labels[label.str]=true } }
        switch name {
        case "buddy_example": testing.expect(t,labels["Allocations: Released (1)"] && labels["Allocations: Arena-managed (1)"] && labels["Releases (1)"])
        case "arena_noop": testing.expect(t,labels["Allocations: Arena-managed (2)"] && !labels["Allocations: Released (1)"])
        case "scanner_storage": testing.expect(t,labels["Allocations: Released (1)"] && labels["Allocations: No release traced (1)"] && !labels["bufio.scanner_init"])
        case "allocator_choice": testing.expect(t,labels["Allocations: Possibly released (1)"] && labels["Possible releases (1)"] && !labels["Releases (1)"])
        }
        checked+=1
    }
    testing.expect_value(t,checked,4)
    v.overview_section=.Notes; v.item= -1
    ui.begin(&a.ui); memory_overview_panel(a,{0,0,1100,800}); ui.end(&a.ui)
    rejected,possible:=false,false
    for cmd in a.ui.commands {
        if label,ok:=cmd.variant.(ui.Command_Text); ok {
            if strings.contains(label.str,"Individual free of kept is unsupported") { rejected=true }
            if strings.contains(label.str,"Individual free of p depends") { possible=true }
            testing.expect(t,!strings.contains(label.str,"free of freed is unsupported"))
        }
    }
    testing.expect(t,rejected && possible)
}

@test
memory_overview_displays_conditional_releases :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    catalog:=e.build_catalog(e.absolute_path("tests/fixtures/memory_conditions"),&e.Config{odin_root=ODIN_ROOT,target="windows_amd64"})
    a:=new(Editor); a.catalog=&catalog
    ui.init(&a.ui,nil,nil); defer ui.destroy(&a.ui)
    a.ui.text_width=proc(_:ui.Font,s:string)->i32 { return i32(len(s))*7 }; a.ui.text_height=proc(_:ui.Font)->i32 { return 16 }
    await_memory_review(a); defer clear_cleanup_review(&a.cleanup_review)
    v:=&a.cleanup_review; v.overview_section=.Procedures
    checked:=0
    for p,i in v.overview.procedures {
        name:=catalog.entries[p.entry].name
        if name!="dropped" && name!="owned" && name!="unknown" { continue }
        v.item=i
        ui.begin(&a.ui); memory_details_panel(a,{0,0,1100,800}); ui.end(&a.ui)
        labels:=make(map[string]bool)
        for cmd in a.ui.commands { if label,ok:=cmd.variant.(ui.Command_Text); ok { labels[label.str]=true } }
        switch name {
        case "dropped": testing.expect(t,labels["Allocations: No release traced (1)"] && !labels["Possible releases (1)"])
        case "owned": testing.expect(t,labels["Allocations: Released (1)"] && labels["Releases (2)"])
        case "unknown":
            testing.expect(t,labels["Allocations: Possibly released (1)"] && labels["Possible releases (1)"] && !labels["Releases (1)"])
            guard_shown:=false
            for label in labels { if strings.has_suffix(label,"if flag") { guard_shown=true } }
            testing.expect(t,guard_shown,"The release row names the caller's guard")
        }
        checked+=1
    }
    testing.expect_value(t,checked,3)
    v.overview_section=.Warnings
    for w,i in v.overview.warnings {
        if w.kind!=.Use_After_Free || catalog.entries[w.site.entry].name!="unknown" { continue }
        v.item=i
        ui.begin(&a.ui); memory_details_panel(a,{0,0,1100,800}); ui.end(&a.ui)
        for cmd in a.ui.commands { if label,ok:=cmd.variant.(ui.Command_Text); ok && label.str=="p may be used after a conditional release" { return } }
    }
    testing.expect(t,false,"The warning details must identify the conditional release")
}

@test
memory_overview_rows_select_details_and_reset :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena); context.allocator=mem.dynamic_arena_allocator(&arena)
    catalog:=e.build_catalog(e.absolute_path("tests/fixtures/memory_overview"),&e.Config{odin_root=ODIN_ROOT})
    a:=new(Editor); a.catalog=&catalog
    ui.init(&a.ui,nil,nil); defer ui.destroy(&a.ui)
    a.ui.text_width=proc(_:ui.Font,s:string)->i32 { return i32(len(s))*7 }; a.ui.text_height=proc(_:ui.Font)->i32 { return 16 }
    await_memory_review(a); defer clear_cleanup_review(&a.cleanup_review)
    v:=&a.cleanup_review
    testing.expect_value(t,v.page,Memory_Page.Overview)
    testing.expect(t,len(v.overview.warnings)>0)

    draw:=proc(a:^Editor) {
        memory_overview_panel(a,gfx.Rectangle{0,0,1000,800})
        memory_details_panel(a,gfx.Rectangle{0,810,1000,400})
    }
    // A warning row selects that warning and lists its stores and resets.
    testing.expect(t,memory_overview_click_text(a,draw,"Temp memory stored in State.title"))
    testing.expect(t,v.item>=0 && v.overview.warnings[v.item].kind==.Temp_Escape && v.has_site && v.site.label=="state.title")
    frame_place:=""
    for reset in v.index.resets { if catalog.entries[reset.site.entry].name=="frame" { frame_place=memory_site_place(a,reset.site) } }
    frame_reset,confirmed:=false,false
    for cmd in a.ui.commands {
        if label,ok:=cmd.variant.(ui.Command_Text); ok {
            if label.str==frame_place { frame_reset=true }
            if label.str=="Matching resets (1)" { confirmed=true }
            testing.expect(t,!strings.contains(label.str,"memory_sample.scoped"),"An unrelated guard on the same thread cannot retire state.title")
        }
    }
    testing.expect(t,frame_reset && confirmed,"The end-of-frame reset retires state.title")
    // A reset in the details offers the Arena resets page for that reset.
    testing.expect(t,memory_overview_click_text(a,draw,"context.temp_allocator   (deferred)",true))
    testing.expect(t,v.site_reset>=0 && v.index.resets[v.site_reset].site.label=="context.temp_allocator")

    // A section starts with no selected row on its first visit.
    testing.expect(t,memory_overview_click_text(a,draw,"Owners ("))
    testing.expect(t,v.overview_section==.Owners && v.item<0)
    testing.expect(t,memory_overview_click_text(a,draw,"State.cache"))
    testing.expect(t,v.item>=0 && v.overview.owners[v.item].status==.Possibly_Released)
    testing.expect(t,memory_overview_click_text(a,draw,"Allocators ("))
    testing.expect(t,memory_overview_click_text(a,draw,"State.arena"))
    testing.expect(t,v.item>=0 && v.overview.allocators[v.item].label=="State.arena")

    // A reset selected in the details opens on the Arena resets page from
    // the inspector.
    testing.expect(t,memory_overview_click_text(a,draw,"Warnings ("))
    testing.expect(t,memory_overview_click_text(a,draw,"Temp memory stored in State.title"))
    testing.expect(t,memory_overview_click_text(a,draw,"context.temp_allocator   (deferred)",true))
    a.right_width=300
    inspector:=proc(a:^Editor) { cleanup_evidence_inspector(a,1400,900) }
    testing.expect(t,memory_overview_click_text(a,inspector,"Review this reset"))
    testing.expect_value(t,v.page,Memory_Page.Resets)
    testing.expect(t,v.reset>=0 && v.index.resets[v.reset].site.label=="context.temp_allocator")
    v.page=.Overview

    // Unreleased memory is a warning; procedures summarize what they free.
    testing.expect(t,memory_overview_click_text(a,draw,"Warnings ("))
    testing.expect(t,memory_overview_click_text(a,draw,"No release traced for list"))
    testing.expect(t,v.item>=0 && v.overview.warnings[v.item].kind==.Unreleased)
    testing.expect(t,memory_overview_click_text(a,draw,"Procedures ("))
    testing.expect(t,memory_overview_click_text(a,draw,"memory_sample.teardown"))
    testing.expect(t,v.item>=0 && v.overview_section==.Procedures && a.catalog.entries[v.overview.procedures[v.item].entry].name=="teardown")
    testing.expect(t,strings.contains(memory_procedure_detail(a,v.overview.procedures[v.item]),"1 release"))

    // The page tabs switch to the reset review and back.
    testing.expect(t,memory_overview_click_text(a,draw,"Arena resets ("))
    testing.expect_value(t,v.page,Memory_Page.Resets)
}

@test
memory_overview_displays_resets_for_the_selected_value :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    catalog:=e.build_catalog(e.absolute_path("tests/fixtures/memory_regions"),&e.Config{odin_root=ODIN_ROOT})
    a:=new(Editor); a.catalog=&catalog
    ui.init(&a.ui,nil,nil); defer ui.destroy(&a.ui)
    a.ui.text_width=proc(_:ui.Font,s:string)->i32 { return i32(len(s))*7 }; a.ui.text_height=proc(_:ui.Font)->i32 { return 16 }
    await_memory_review(a); defer clear_cleanup_review(&a.cleanup_review)
    v:=&a.cleanup_review
    draw:=proc(a:^Editor) { memory_details_panel(a,{0,0,1100,1000}) }
    // Read the source rows actually rendered under each reset heading.
    displayed :: proc(a:^Editor) -> map[string]string {
        ui.begin(&a.ui); memory_details_panel(a,{0,0,1100,1000}); ui.end(&a.ui)
        groups:=make(map[string]string); group:=""
        for cmd in a.ui.commands {
            if label,ok:=cmd.variant.(ui.Command_Text); ok {
                if strings.has_prefix(label.str,"Matching resets (") { group="matching"; continue }
                if strings.has_prefix(label.str,"Possible resets (") { group="possible"; continue }
                if group!="" { groups[strings.split(label.str,"   ·   if ")[0]]=group }
            }
        }
        return groups
    }
    checked:=0
    for w,i in v.overview.warnings {
        name:=catalog.entries[w.site.entry].name
        if name=="conditional_guard" && w.kind==.Temp_Escape || name=="unsupported_free" && w.kind==.Arena_Release {
            v.overview_section=memory_warning_section(w.kind); memory_overview_select(v,i)
            groups:=displayed(a)
            for reset in v.index.resets {
                if reset.site.entry!=w.site.entry { continue }
                expected:="possible" if name=="conditional_guard" else ("" if reset.scoped else "matching")
                testing.expectf(t,groups[memory_site_place(a,reset.site)]==expected,"%s for %s",reset.site.text,name)
                checked+=1
            }
        }
    }
    v.overview_section=.Procedures
    for p,i in v.overview.procedures {
        if catalog.entries[p.entry].name!="end_regions" { continue }
        memory_overview_select(v,i)
        for allocation in ([]string{"keep","scratch"}) {
            testing.expect(t,memory_overview_click_text(a,draw,allocation))
            groups:=displayed(a)
            for reset in v.index.resets {
                if reset.site.entry!=p.entry { continue }
                expected:="matching" if reset.scoped==(allocation=="scratch") else ""
                testing.expect_value(t,groups[memory_site_place(a,reset.site)],expected)
                checked+=1
            }
        }
    }
    testing.expect_value(t,checked,8)
}

@test
memory_overview_refresh_waits_for_cached_syntax :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena)
    defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)

    root:=e.absolute_path("tests/fixtures/memory_overview")
    config:=e.Config{odin_root=ODIN_ROOT}
    workspace:=test_project_path(t)
    cache:=e.index_cache_path(workspace)
    catalog:=e.build_catalog(root,&config,cache_path=cache)

    a:=new(Editor)
    defer clear_cleanup_review(&a.cleanup_review)
    a.catalog=&catalog
    await_memory_review(a)
    allocations:=len(a.cleanup_review.index.allocations)
    resets:=len(a.cleanup_review.index.resets)
    warnings:=len(a.cleanup_review.overview.warnings)
    if !testing.expect(t,allocations>0 && resets>0 && warnings>0,"The initial review has findings") { return }

    // Refresh clears the review. Hold the cached catalog at the preview stage
    // so the test does not depend on the timing of the indexing worker.
    invalidate_tab_catalogs(a)
    refreshed:e.Catalog
    syntax:e.Catalog_Syntax
    e.build_catalog_into(&refreshed,root,&config,nil,cache,&syntax)
    if !testing.expect(t,refreshed.syntax_pending && !syntax.stale,"The cached refresh supplies a preview before syntax") { return }
    a.catalog=&refreshed
    await_memory_review(a)
    testing.expect(t,!a.cleanup_review.ready,"An incomplete catalog cannot populate the review")

    e.apply_catalog_syntax(a.catalog,&syntax)
    await_memory_review(a)
    testing.expect(t,a.cleanup_review.ready)
    testing.expect_value(t,len(a.cleanup_review.index.allocations),allocations)
    testing.expect_value(t,len(a.cleanup_review.index.resets),resets)
    testing.expect_value(t,len(a.cleanup_review.overview.warnings),warnings)
}

@test
memory_overview_explains_wrapper_backing_and_capabilities :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_wrappers"); defer path_test_close(a)
    path_test_click(t,a,path_test_overview,"Allocators (")
    check :: proc(t:^testing.T,a:^Editor,label:string,want:[]string,exact:=true) {
        path_test_click(t,a,path_test_overview,label,exact)
        ui.begin(&a.ui); path_test_details(a); ui.end(&a.ui)
        for needle in want {
            found:=false
            for cmd in a.ui.commands { if text,ok:=cmd.variant.(ui.Command_Text); ok && strings.contains(text.str,needle) { found=true; break } }
            testing.expectf(t,found,"%s did not display %s",label,needle)
        }
    }
    check(t,a,"Tracking · nested.outer",{"Backing allocator · Tracking · nested.inner","Payload storage owner · heap",
        "Free_All · unsupported","Bookkeeping allocator · heap","bad_free_array","Operations that may grow capacity"})
    check(t,a,"Tracking · arena_tracker.t (wrappers.odin:",{"Free · unsupported","Free_All · supported","Tracker destruction"},false)
    check(t,a,"Opaque · opaque.a",{"Payload storage owner · unknown","Free · unknown","Resize · unknown"})
    check(t,a,"Custom · custom.a",{"Allocator procedure · selective","Resize · unsupported"})
    check(t,a,"Custom · noop.h",{"Free · returns successfully without changing storage"})
    v:=&a.cleanup_review
    for w,i in v.overview.warnings {
        if w.kind!=.Arena_Release || a.catalog.entries[w.site.entry].name!="noop" { continue }
        v.overview_section=.Notes; memory_overview_select(v,i)
        ui.begin(&a.ui); path_test_details(a); ui.end(&a.ui)
        for cmd in a.ui.commands {
            if text,ok:=cmd.variant.(ui.Command_Text); ok && strings.contains(text.str,"Free leaves storage live") { return }
        }
    }
    testing.expect(t,false,"Missing source row for the successful no-op free")
}

@test
memory_overview_explains_external_contract_and_unknown_call :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_boundaries/project"); defer path_test_close(a)
    path_test_click(t,a,path_test_overview,"Procedures (")
    check :: proc(t:^testing.T,a:^Editor,name,label,why,proof:string) {
        path_test_click(t,a,path_test_overview,name,true)
        path_test_click(t,a,path_test_details,label)
        ui.begin(&a.ui); path_test_details(a); ui.end(&a.ui)
        explanation,reference:=false,false
        for command in a.ui.commands {
            if line,ok:=command.variant.(ui.Command_Text); ok {
                explanation=explanation || strings.contains(line.str,why)
                reference=reference || strings.contains(line.str,proof)
            }
        }
        testing.expectf(t,explanation && reference,"%s: explanation %v, reference %v",label,explanation,reference)
    }
    check(t,a,"boundaries.font_handoff","Transfer · TTF.OpenFontIO","only the font owns stream cleanup","wiki.libsdl.org/SDL3_ttf/TTF_OpenFontIO")
    check(t,a,"boundaries.unknown_effect","Unknown · opaque","Ownership and result effects are unknown","boundaries.odin")
}


@test
memory_overview_toolbar_opens_and_reuses_tab :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)

    a:=path_test_editor("tests/fixtures/memory_overview",ready=false); defer path_test_close(a)
    a.tabs.items[0].map_kind=.None
    draw :: proc(a:^Editor) { toolbar(a,1200) }
    catalog:=a.catalog
    a.catalog=nil
    path_test_click(t,a,draw,"Memory overview",true)
    testing.expect(t,len(a.tabs.items)==1 && !cleanup_tab_active(a))

    index:=e.Job{kind=.Index,index_progress={stage=.Source_Files,total=12}}
    a.index_job=&index
    path_test_click(t,a,draw,"Memory overview",true)
    if !testing.expect(t,len(a.tabs.items)==2 && cleanup_tab_active(a),"Memory overview can open while the project index is running") { return }
    a.index_job=nil; a.catalog=catalog
    existing:=a.tabs.items[a.tabs.active]
    right_aligned:=false
    for command in a.ui.commands {
        if label,ok:=command.variant.(ui.Command_Text); ok && label.str=="Memory overview" {
            right_aligned=command.clip.x+command.clip.w==1200-a.ui.style.padding
        }
    }
    testing.expect(t,right_aligned,"The Memory overview button is aligned to the right margin")
    switch_editor_tab(a,0)
    a.explore_only=true
    path_test_click(t,a,draw,"Memory overview",true)
    testing.expect(t,len(a.tabs.items)==2 && a.tabs.items[a.tabs.active]==existing)

    // On a narrow toolbar the icon opens the same tab.
    switch_editor_tab(a,0)
    ui.begin(&a.ui); toolbar(a,400); ui.end(&a.ui)
    for command in a.ui.commands {
        icon,ok:=command.variant.(ui.Command_Icon)
        if !ok || icon.id!=.MEMORY { continue }
        testing.expect_value(t,icon.rect.x+icon.rect.w,400-a.ui.style.padding)
        x,y:=icon.rect.x+icon.rect.w/2,icon.rect.y+icon.rect.h/2
        ui.input_mouse_down(&a.ui,x,y,.LEFT); ui.input_mouse_up(&a.ui,x,y,.LEFT)
        ui.begin(&a.ui); toolbar(a,400); ui.end(&a.ui)
        service_editor_tab_request(a)
        testing.expect(t,len(a.tabs.items)==2 && a.tabs.items[a.tabs.active]==existing)
        return
    }
    testing.expect(t,false,"The narrow toolbar still shows the Memory overview button")
}

@test
project_map_toolbar_buttons_open_and_reuse_separate_tabs :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)

    a:=path_test_editor("tests/fixtures/memory_overview",ready=false); defer path_test_close(a)
    a.tabs.items[0].map_kind=.None
    a.explore_only=true
    draw :: proc(a:^Editor) { toolbar(a,1200) }
    maps:=[?]struct { label:string, kind:Tab_Action, icon:ui.Icon }{
        {"Project packages",.Packages,.FOLDER}, {"Project overview",.Overview,.BRAND},
    }
    catalog:=a.catalog
    a.catalog=nil
    for view in maps {
        path_test_click(t,a,draw,view.label,true)
        testing.expect_value(t,len(a.tabs.items),1)
    }
    a.catalog=catalog
    tabs:[len(maps)]^Editor_Tab
    for view,i in maps {
        path_test_click(t,a,draw,view.label,true)
        if !testing.expect_value(t,len(a.tabs.items),i+2) { return }
        tab:=a.tabs.items[a.tabs.active]
        testing.expect_value(t,tab.map_kind,view.kind)
        testing.expect(t,relation_view(a) && a.relation_overview==(view.kind==.Overview))
        tabs[i]=tab
    }

    for view,i in maps {
        ui.begin(&a.ui); toolbar(a,400); ui.end(&a.ui)
        target:ui.Rect
        for command in a.ui.commands {
            if icon,ok:=command.variant.(ui.Command_Icon); ok && icon.id==view.icon && icon.rect.x>target.x {
                target=icon.rect
            }
        }
        if !testing.expectf(t,target.w>0,"Missing narrow toolbar button for %s",view.label) { return }
        x,y:=target.x+target.w/2,target.y+target.h/2
        ui.input_mouse_down(&a.ui,x,y,.LEFT); ui.input_mouse_up(&a.ui,x,y,.LEFT)
        ui.begin(&a.ui); toolbar(a,400); ui.end(&a.ui)
        service_editor_tab_request(a)
        testing.expect(t,len(a.tabs.items)==3 && a.tabs.items[a.tabs.active]==tabs[i])
    }
}
