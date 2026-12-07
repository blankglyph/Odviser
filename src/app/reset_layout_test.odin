package main

import "base:runtime"
import "core:mem"
import "core:testing"
import e "../engine"
import gfx "../desktop"

@test
reset_authored_layout_after_reopening_preserves_edits_and_other_scopes :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=Editor{project=e.new_project(),canvas={0,0,800,600}}
    a.selection=make(map[e.Id]bool)
    defer clear_editor_history(&a)
    a.active_graph=e.create_graph(&a.project,"demo",".","main")
    g:=current_graph(&a)
    placed:=e.Vec2{123,45}
    id:=e.create_node(&a.project,g,.Literal,g.root_scope,placed)
    loop:=e.create_node(&a.project,g,.While,g.root_scope,{250,-20})
    body:=e.node_by_id(g,loop).body_scope
    inner:=e.create_node(&a.project,g,.Literal,body,{60,12})
    a.selected=id; a.selection[id]=true
    begin_move(&a,g)
    moved:=e.Vec2{-340,127}
    node:=e.node_by_id(g,id)
    node.position=moved; node.value="42"; node.collapsed=true
    e.node_by_id(g,inner).position={834,210}
    g.pan={800,490}; g.zoom=0.2

    saved:=e.snapshot(&a.project)
    reopened:e.Project
    testing.expect(t,e.restore(saved,&reopened))
    a.project=reopened
    reset_node_layout(&a)
    g=current_graph(&a); node=e.node_by_id(g,id)
    testing.expect(t,node.position==placed && node.value=="42" && node.collapsed)
    testing.expect(t,a.selected==id && a.selection[id])
    testing.expect(t,e.node_by_id(g,inner).position==(e.Vec2{834,210}))
    testing.expect(t,g.pan!=(e.Vec2{800,490}))
    project_allocator:=context.allocator
    context.allocator=runtime.default_context().allocator
    restored:=e.undo(&a.history,&a.project,project_allocator)
    context.allocator=project_allocator
    testing.expect(t,restored)
    g=current_graph(&a)
    testing.expect(t,e.node_by_id(g,id).position==moved && g.pan==(e.Vec2{800,490}) && g.zoom==0.2)
}

@test
file_frames_follow_declarations_and_keep_independent_layouts :: proc(t:^testing.T) {
    arena:mem.Dynamic_Arena
    mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
    context.allocator=mem.dynamic_arena_allocator(&arena)
    a:=Editor{view_mode=.Relationships,view_key="relationships:test",relation_overview=true,viewing=true,canvas={0,0,900,600},project=e.new_project()}
    mem.dynamic_arena_init(&a.view_arena); defer mem.dynamic_arena_destroy(&a.view_arena)
    defer clear_editor_history(&a)
    a.root=e.absolute_path("tests/fixtures")
    left,right:=e.join_path(a.root,"left","main.odin"),e.join_path(a.root,"right","main.odin")
    g:=&a.view; g.zoom=1; g.read_only=true
    append(&g.nodes,
        e.Node{id=1,type_name="Procedure",source={file=left},position={400,210}},
        e.Node{id=2,type_name="Procedure",source={file=right}},
        e.Node{id=3,type_name="Type",source={file=left}},
        e.Node{id=4,type_name="Package",source={file=left}},
        e.Node{id=5,type_name="Unresolved call",source={file=right}},
    )
    a.selected=1
    _=restore_projected_layout(&a)
    g.nodes[0].position={81,-102}; g.pan={24,72}; g.zoom=.67
    set_relationship_file_grouping(&a,true)
    frames:=a.relationship_files.frames[:]
    if !testing.expect(t,len(frames)==4) { return }
    testing.expect(t,frames[0].name=="main.odin" && frames[1].name=="main.odin" && frames[0].directory!=frames[1].directory)
    testing.expect(t,frames[2].name=="Packages" && frames[3].name=="Unresolved")
    testing.expect(t,frames[0].glyph==FILE_GLYPH && frames[1].glyph==FILE_GLYPH)
    testing.expect(t,frames[2].glyph==FOLDER_GLYPH && frames[3].glyph==UNRESOLVED_GLYPH)
    testing.expect_value(t,relationship_node_glyph(&g.nodes[0]),catalog_symbol_icon(.Procedure))
    testing.expect_value(t,relationship_node_glyph(&g.nodes[2]),catalog_symbol_icon(.Type))
    testing.expect_value(t,relationship_node_glyph(&g.nodes[3]),FOLDER_GLYPH)
    testing.expect_value(t,relationship_node_glyph(&g.nodes[4]),UNRESOLVED_GLYPH)
    for &f,i in frames {
        r:=file_frame_rect(&a,g,&f)
        for &other in frames[i+1:] { testing.expect(t,!gfx.overlaps(r,file_frame_rect(&a,g,&other))) }
        for index in f.members {
            n:=node_rect(&a,g,&g.nodes[index])
            testing.expect(t,gfx.contains({n.x,n.y},r) && gfx.contains({n.x+n.width,n.y+n.height},r))
        }
    }
    r:=file_frame_rect(&a,g,&frames[0])
    testing.expect(t,begin_file_frame_drag(&a,g,{r.x+5,r.y+5}) && len(a.move_positions)==2 && 1 in a.move_positions && 3 in a.move_positions)
    for &node in g.nodes { if node.id in a.move_positions { node.position+=e.Vec2{26,80} } }
    cancel_canvas_gesture(&a)
    testing.expect_value(t,g.nodes[0].position,a.relationship_files.positions[0])
    g.nodes[0].position={-39,-74}; g.pan={8,16}; g.zoom=.83
    set_relationship_file_grouping(&a,false)
    testing.expect(t,g.nodes[0].position=={81,-102} && g.pan=={24,72} && g.zoom==.67)
    set_relationship_file_grouping(&a,true)
    testing.expect(t,g.nodes[0].position=={-39,-74} && g.pan=={8,16} && g.zoom==.83 && a.selected==1)
    reset_node_layout(&a)
    for node,i in g.nodes { testing.expect_value(t,node.position,a.relationship_files.positions[i]) }
}
