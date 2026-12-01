package main

import "core:mem"
import "core:fmt"
import "core:testing"
import "core:strings"
import e "../engine"

@test
memory_type_overview_opens_record :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_types")
    mem.dynamic_arena_init(&a.session_arena)
    defer { path_test_close(a); mem.dynamic_arena_destroy(&a.session_arena) }
    path_test_click(t,a,path_test_overview,"Types (")
    path_test_click(t,a,path_test_overview,"lifecycles.Packet",true)
    path_test_click(t,a,path_test_details,"title · string")
    path_test_click(t,a,path_test_inspector,"Open type graph")
    testing.expect(t,type_root_view(a) && a.type_view.description.name=="Packet" && a.selected!=0)
}

type_test_field :: proc(t:^testing.T,a:^Editor,record,field:string) {
    v:=&a.cleanup_review
    if v.overview_section!=.Types { path_test_click(t,a,path_test_overview,"Types (") }
    path_test_click(t,a,path_test_overview,record,true)
    path_test_click(t,a,path_test_details,field)
}

@test
memory_type_preserves_two_instances_on_one_allocation_site :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_types"); defer path_test_close(a)
    v:=&a.cleanup_review
    type_test_field(t,a,"lifecycles.Pair","data · string")
    path_test_click(t,a,path_test_details,"assigned value · released.data")
    path_test_click(t,a,path_test_details,"Release · delete(released.data")
    path_test_click(t,a,path_test_inspector,"Open procedure")
    path_test_step(t,a,"two_instances","delete(released.data, runtime.heap_allocator())",.Release)
    released:=a.tabs.items[a.tabs.active].path
    path_test_click(t,a,path_test_graph,"Return to overview")
    path_test_click(t,a,path_test_details,"assigned value · retained.data")
    path_test_click(t,a,path_test_details,"No release traced ·")
    path_test_click(t,a,path_test_inspector,"Open procedure")
    path_test_step(t,a,"two_instances","retained.data = fresh()",.Field_Store)
    retained:=a.tabs.items[a.tabs.active].path
    first:=memory_selected_path(v,released.choice); second:=memory_selected_path(v,retained.choice)
    testing.expect(t,first.allocation==second.allocation && first.call!=second.call && first.allocator==second.allocator)
    testing.expect(t,first.fate==.Released && second.fate==.Unreleased)
    for s in second.steps { testing.expect(t,s.kind!=.Release && !strings.contains(s.site.text,"released.data")) }
    path_test_click(t,a,path_test_graph,"Return to overview")
    testing.expect(t,v.type_write==retained.type_write && v.type_field==retained.type_field && v.type_write!=released.type_write)
}

@test
memory_type_keeps_field_roles_and_cleanup_contracts :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_types"); defer path_test_close(a)
    v:=&a.cleanup_review
    type_test_field(t,a,"lifecycles.Packet","title · string")
    path_test_click(t,a,path_test_details,"borrowed static storage · b.title")
    borrowed:=memory_selected_path(v,v.path_choice)
    testing.expect(t,borrowed.allocation<0 && borrowed.steps[0].kind==.Static_Storage)
    path_test_click(t,a,path_test_details,"Ownership (")
    path_test_click(t,a,path_test_details,"Borrowed · title (title_owned)")
    state:=memory_selected_path(v,v.path_choice)
    testing.expect(t,strings.contains(v.site.text,"primary(&b") && v.index.ownership[state.ownership-1].state==.Borrowed)
    for s in state.steps { testing.expect(t,s.kind!=.Release && s.kind!=.Release_Attempt) }
    path_test_click(t,a,path_test_details,"Cleanup (2)",true)
    f:=v.index.type_memory.fields[v.type_field-1]
    cleanup:=make(map[string]bool)
    for ri in f.releases {
        rel:=v.index.releases[ri]; cleanup[a.catalog.entries[rel.site.entry].name]=true
        testing.expect_value(t,e.memory_field_guard(&v.index,a.catalog,rel.site),"p.title_owned")
    }
    testing.expect(t,cleanup["primary"] && cleanup["alternate"])
    path_test_click(t,a,path_test_details,"delete(p.title, allocator)")
    path_test_click(t,a,path_test_inspector,"Open procedure")
    path_test_step(t,a,"primary","delete(p.title, allocator)",.Release)
    path_test_click(t,a,path_test_graph,"Previous step")
    path_test_step(t,a,"primary","p.title_owned",.Condition)
    path_test_click(t,a,path_test_graph,"Return to overview")
    testing.expect(t,v.type_section==.Cleanup)

    type_test_field(t,a,"lifecycles.Packet","optional · ^int")
    path_test_click(t,a,path_test_details,"fresh allocation · a.optional · if flag")
    path_test_click(t,a,path_test_details,"Release · free(a.optional")
    path_test_click(t,a,path_test_inspector,"Open procedure")
    path_test_step(t,a,"construct","free(a.optional, allocator)",.Release)
    path_test_click(t,a,path_test_graph,"Return to overview")
    type_test_field(t,a,"lifecycles.Packet","external · rawptr")
    path_test_click(t,a,path_test_details,"assigned value · b.external")
    unresolved:=memory_selected_path(v,v.path_choice)
    testing.expect(t,unresolved.stop==.Unknown_Origin && unresolved.allocator<0 && unresolved.allocation<0)
    path_test_click(t,a,path_test_inspector,"Open procedure")
    path_test_step(t,a,"construct","b.external = external",.Field_Store)
    path_test_click(t,a,path_test_graph,"Return to overview")

    type_test_field(t,a,"lifecycles.Packet","view · []u8")
    path_test_click(t,a,path_test_details,"borrowed view · a.view")
    view:=memory_selected_path(v,v.path_choice); saw_view:=false
    for step in view.steps { if step.kind==.Backing_Borrow && strings.contains(step.site.text,"transmute") { saw_view=true } }
    testing.expect(t,saw_view && view.allocation>=0)
    type_test_field(t,a,"lifecycles.Packet","child · Child")
    path_test_click(t,a,path_test_details,"child.text · Field · fresh allocation")
    path_test_click(t,a,path_test_details,"Release · delete(a.child.text")
    path_test_click(t,a,path_test_inspector,"Open procedure")
    path_test_step(t,a,"construct","delete(a.child.text, allocator)",.Release)
    path_test_click(t,a,path_test_graph,"Return to overview")
    type_test_field(t,a,"lifecycles.Directory","children · [dynamic]Child")
    path_test_click(t,a,path_test_details,"Inspect element type · Child")
    testing.expect_value(t,a.catalog.entries[v.index.type_memory.records[v.item].entry].name,"Child")
}

@test
memory_type_map_members_reach_their_own_release :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_types"); defer path_test_close(a)
    type_test_field(t,a,"lifecycles.Packet","lookup · map")
    v:=&a.cleanup_review; origins:=make(map[int]bool)
    for sample in ([]struct {part,release:string}{
        {"Map key","delete(key, allocator)"},{"Map value","delete(value, allocator)"},{"Backing storage","delete(a.lookup)"},
    }) {
        path_test_click(t,a,path_test_details,fmt.tprintf("%s · fresh allocation",sample.part))
        origin:=memory_selected_path(v,v.path_choice)
        origins[origin.allocation]=true
        path_test_click(t,a,path_test_details,fmt.tprintf("Release · %s",sample.release))
        path_test_click(t,a,path_test_inspector,"Open procedure")
        path_test_step(t,a,"construct",sample.release,.Release)
        path_test_click(t,a,path_test_graph,"Return to overview")
    }
    testing.expect(t,len(origins)==3 && -1 not_in origins)
}

@test
memory_type_allocator_evidence_distinguishes_shared_initializer :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_types"); defer path_test_close(a)
    type_test_field(t,a,"lifecycles.Heap_Cell","ptr · ^int")
    path_test_click(t,a,path_test_details,"fresh allocation · c.ptr")
    path_test_click(t,a,path_test_details,"Call argument · initialize(&two, context.temp_allocator)")
    v:=&a.cleanup_review; temp:=memory_selected_path(v,v.path_choice)
    testing.expect(t,temp.fate==.Temp)
    for step in temp.steps { testing.expect(t,step.kind!=.Release) }
    path_test_click(t,a,path_test_inspector,"Open procedure")
    path_test_step(t,a,"two_funders","initialize(&two, context.temp_allocator)",.Argument)
    path_test_click(t,a,path_test_graph,"Return to overview")
    path_test_click(t,a,path_test_details,"Call argument · initialize(&one, runtime.heap_allocator())")
    heap:=memory_selected_path(v,v.path_choice)
    testing.expect(t,heap.fate==.Released && heap.allocator!=temp.allocator && heap.allocation==temp.allocation)
    path_test_click(t,a,path_test_details,"Release · free(one.ptr")
    path_test_click(t,a,path_test_inspector,"Open procedure")
    path_test_step(t,a,"two_funders","free(one.ptr, runtime.heap_allocator())",.Release)
}

@test
memory_type_literal_keeps_keys_values_and_backing_separate :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_types"); defer path_test_close(a)
    type_test_field(t,a,"lifecycles.Packet","lookup · map")
    for sample in ([]struct {part,literal:string}{{"Map key","\"id\""},{"Map value","\"fixed\"" }}) {
        path_test_click(t,a,path_test_details,fmt.tprintf("%s · borrowed static storage · lookup",sample.part),true)
        v:=&a.cleanup_review
        path:=memory_selected_path(v,v.path_choice)
        testing.expect(t,path.allocation<0 && path.steps[0].kind==.Static_Storage)
        testing.expect_value(t,path.steps[0].site.text,sample.literal)
    }
    for sample in ([]struct {part,release:string}{
        {"Map key","delete(k)"},{"Map value","delete(v)"},{"Backing storage","delete(p.lookup)"},
    }) {
        path_test_click(t,a,path_test_details,fmt.tprintf("%s · fresh allocation · lookup",sample.part),true)
        path_test_click(t,a,path_test_details,fmt.tprintf("Release · %s",sample.release),true)
        path_test_click(t,a,path_test_inspector,"Open procedure")
        path_test_step(t,a,"from_literal",sample.release,.Release)
        path_test_click(t,a,path_test_graph,"Return to overview")
    }
}

@test
memory_type_same_statement_matches_the_returned_key_or_value :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_types"); defer path_test_close(a)
    type_test_field(t,a,"lifecycles.Packet","lookup · map")
    v:=&a.cleanup_review; seen:=make(map[e.Memory_Field_Part]int)
    field:=v.index.type_memory.fields[v.type_field-1]
    for wi in field.writes {
        w:=v.index.type_memory.writes[wi]
        if w.site.label!="p.lookup[fresh()]" { continue }
        path:=memory_selected_path(v,{true,{.Field_Write,wi,0}})
        matches:=e.memory_field_alternatives(&v.lookup,wi)
        if !testing.expect_value(t,len(matches.rows),1) { continue }
        outcome:=memory_selected_path(v,{true,matches.rows[0].selection})
        testing.expect(t,!matches.limited && path.allocation==outcome.allocation)
        seen[w.part]=outcome.call
        found:=false
        for step in outcome.steps { if step.kind==.Release { found=true; testing.expect_value(t,step.site.text,"delete(key, runtime.heap_allocator())") } }
        testing.expect_value(t,found,w.part==.Key)
    }
    testing.expect(t,len(seen)==2 && seen[.Key]!=seen[.Value])
}

@test
memory_type_dynamic_array_distinguishes_borrowed_and_owned_elements :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_types"); defer path_test_close(a)
    type_test_field(t,a,"lifecycles.Labels","items · [dynamic]string")
    path_test_click(t,a,path_test_details,"Array element · borrowed static storage")
    path:=memory_selected_path(&a.cleanup_review,a.cleanup_review.path_choice)
    testing.expect(t,path.allocation<0 && path.steps[0].kind==.Static_Storage)
    for sample in ([]struct{role,release:string}{{"Array element","delete(l.items[1], runtime.heap_allocator())"},{"Backing storage","delete(l.items)"}}) {
        path_test_click(t,a,path_test_details,fmt.tprintf("%s · fresh allocation",sample.role))
        path_test_click(t,a,path_test_details,fmt.tprintf("Release · %s",sample.release))
        path_test_click(t,a,path_test_inspector,"Open procedure")
        path_test_step(t,a,"fill_list",sample.release,.Release)
        path_test_click(t,a,path_test_graph,"Return to overview")
    }
}

@test
memory_type_nested_literal_keeps_the_selected_instance :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_types"); defer path_test_close(a)
    v:=&a.cleanup_review
    type_test_field(t,a,"lifecycles.Packet","child · Child")
    field:=v.index.type_memory.fields[v.type_field-1]
    copied:=false
    for wi in field.writes {
        w:=v.index.type_memory.writes[wi]
        if w.site.text=="child=original" { copied=true; testing.expect_value(t,len(w.children),0) }
    }
    testing.expect(t,copied)
    for member in field.nested_writes {
        testing.expect(t,!strings.contains(v.index.type_memory.writes[member.write].site.text,"before replacement"))
    }
    type_test_field(t,a,"lifecycles.Envelope","packet · Packet")
    path_test_click(t,a,path_test_details,"packet.child.text · Field · fresh allocation")
    path_test_click(t,a,path_test_details,"Release · delete(direct.packet.child.text)")
    path_test_click(t,a,path_test_inspector,"Open procedure")
    path_test_step(t,a,"copy_child","delete(direct.packet.child.text)",.Release)
}
