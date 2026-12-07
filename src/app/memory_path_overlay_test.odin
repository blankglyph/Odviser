package main

import "core:mem"
import "core:strings"
import "core:testing"
import ui "../ui"

@test
memory_path_badges_join_consecutive_steps :: proc(t:^testing.T) {
    testing.expect_value(t,memory_path_badge([]int{4}),"5")
    testing.expect_value(t,memory_path_badge([]int{2,3}),"3–4")
    testing.expect_value(t,memory_path_badge([]int{0,2,3,4,8}),"1, 3–5, 9")
}

// A graph tab opened from a path marks the path's nodes in that procedure,
// and its Memory lifetimes tab lists the path's own storage first.
@test
memory_path_marks_graph_nodes_and_leads_the_drawer :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=path_test_editor("tests/fixtures/memory_call_fates"); defer path_test_close(a)
    defer destroy_memory_view(&a.memory_view)
    path_test_click(t,a,path_test_overview,"Warnings (")
    path_test_click(t,a,path_test_overview,"leaked   ·")
    path_test_click(t,a,path_test_inspector,"Open procedure")
    path_test_step(t,a,"two_callers","remember()",.Result)
    g:=current_graph(a)
    nodes,path,current,ok:=memory_path_nodes(a,g)
    if !testing.expect(t,ok && len(nodes)>=2) { return }
    marked:=0; current_node:=false
    for item,k in nodes {
        testing.expect(t,len(item.steps)>0 && canvas_node_by_id(a,g,item.node)!=nil)
        for s,j in item.steps {
            marked+=1
            testing.expect_value(t,a.catalog.entries[path.steps[s].site.entry].name,"two_callers")
            if j>0 { testing.expect(t,s>item.steps[j-1]) }
            if s==current { current_node=item.node==a.tabs.items[a.tabs.active].path_node }
        }
        if k>0 { testing.expect(t,item.steps[0]>nodes[k-1].steps[0]) }
    }
    in_procedure:=0
    for s in path.steps { if a.catalog.entries[s.site.entry].name=="two_callers" { in_procedure+=1 } }
    testing.expect(t,marked>=2 && marked<=in_procedure && current_node)

    // The timeline leads with the leaked value, though freed is declared first.
    a.memory_view.enabled=true; a.memory_view.lifetimes_selected=true; memory_prepare(a,g)
    a.bottom_height=420
    ui.begin(&a.ui); bottom_panel(a,1400,1144); ui.end(&a.ui)
    y :: proc(a:^Editor,label:string) -> i32 {
        for c in a.ui.commands { if text,found:=c.variant.(ui.Command_Text); found && text.str==label { return text.pos[1] } }
        return -1
    }
    on_path:=false
    for c in a.ui.commands { if text,found:=c.variant.(ui.Command_Text); found && strings.has_prefix(text.str,"On the selected path") { on_path=true } }
    leaked,freed:=y(a,"leaked"),y(a,"freed")
    testing.expect(t,on_path && leaked>=0 && freed>=0 && leaked<freed)
}
