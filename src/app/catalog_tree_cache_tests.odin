package main

import "core:mem"
import "core:testing"
import e "../engine"
import ui "../ui"

when ODIN_TEST {
    catalog_cache_test_editor :: proc() -> ^Editor {
        a:=new(Editor)
        a.root=e.absolute_path("tests/fixtures/declarations")
        a.catalog=new(e.Catalog)
        a.catalog.root=a.root
        a.include_tests=true; a.show_inactive=true
        a.catalog_expanded.states=make(map[string]bool)
        a.catalog_filter_expanded.states=make(map[string]bool)
        source_directory:=e.join_path(a.root,"src")
        source_file:=e.join_path(source_directory,"cache-fixture.odin")
        append(&a.catalog.directories,a.root,source_directory,e.join_path(a.root,"empty"))
        append(&a.catalog.entries,
            e.Catalog_Entry{key="package",name="cache",package_name="cache",package_path=source_directory,kind=.Package,project_source=true,active=true},
            e.Catalog_Entry{key="alpha",name="alpha",package_name="cache",package_path=source_directory,kind=.Procedure,project_source=true,active=true,source={file=source_file,offset=10}},
            e.Catalog_Entry{key="Beta",name="Beta",package_name="cache",package_path=source_directory,kind=.Type,project_source=true,active=true,source={file=source_file,offset=30}},
            e.Catalog_Entry{key="import",name="fmt",package_path=source_directory,kind=.Import,project_source=true,active=true,source={file=source_file,offset=5}},
        )
        return a
    }

    catalog_cache_expect_tree_matches :: proc(t:^testing.T,a:^Editor,expanded:^Catalog_Tree_Expansion,reveal:View_Selection={}) {
        matches:=catalog_matches(a)
        actual_matches:=cached_catalog_matches(a)
        testing.expect_value(t,len(actual_matches),len(matches))
        for match,index in matches { testing.expect_value(t,actual_matches[index],match) }
        filtering:=catalog_tree_filtering(a)
        expected:=build_catalog_tree(a,matches[:],expanded.states,filtering,reveal)
        actual:=cached_catalog_tree(a,expanded,filtering,reveal)
        testing.expect_value(t,len(actual),len(expected))
        for row,index in expected {
            if index>=len(actual) { break }
            other:=actual[index]
            testing.expect(t,other==row)
        }
    }

    @(test)
    catalog_cache_reuses_rows_and_only_reflattens_expansion :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        a:=catalog_cache_test_editor(); defer destroy_catalog_tree_cache(&a.catalog_tree_cache)
        catalog_cache_expect_tree_matches(t,a,&a.catalog_expanded)
        cache:=&a.catalog_tree_cache
        testing.expect_value(t,cache.match_builds,u64(1))
        testing.expect_value(t,cache.hierarchy_builds,u64(1))
        testing.expect_value(t,cache.row_builds,u64(1))
        row_data:=raw_data(cache.rows)
        match_data:=raw_data(cache.matches)
        project_pos,project_out_count:=arena.current_pos,len(arena.out_band_allocations)
        cache_pos,cache_out_count:=cache.arena.current_pos,len(cache.arena.out_band_allocations)
        reused:=true
        for _ in 0..<200 {
            matches:=cached_catalog_matches(a)
            rows:=cached_catalog_tree(a,&a.catalog_expanded,false)
            reused=reused && raw_data(matches)==match_data && raw_data(rows)==row_data
        }
        testing.expect(t,reused)
        testing.expect(t,arena.current_pos==project_pos && len(arena.out_band_allocations)==project_out_count)
        testing.expect(t,cache.arena.current_pos==cache_pos && len(cache.arena.out_band_allocations)==cache_out_count)
        testing.expect_value(t,cache.match_builds,u64(1))
        testing.expect_value(t,cache.hierarchy_builds,u64(1))
        testing.expect_value(t,cache.row_builds,u64(1))

        root_key:=catalog_tree_path_key(.Directory,a.root)
        set_catalog_tree_expansion(&a.catalog_expanded,root_key,false)
        rows:=cached_catalog_tree(a,&a.catalog_expanded,false)
        testing.expect_value(t,len(rows),1)
        testing.expect_value(t,cache.match_builds,u64(1))
        testing.expect_value(t,cache.hierarchy_builds,u64(1))
        testing.expect_value(t,cache.row_builds,u64(2))
        set_catalog_tree_expansion(&a.catalog_expanded,root_key,true)
        source_file:=e.join_path(a.root,"src","cache-fixture.odin")
        set_catalog_tree_expansion(&a.catalog_expanded,catalog_tree_path_key(.File,source_file),true)
        catalog_cache_expect_tree_matches(t,a,&a.catalog_expanded)
        testing.expect_value(t,cache.hierarchy_builds,u64(1))
        testing.expect_value(t,cache.row_builds,u64(3))
    }

    @(test)
    source_scan_animates_beside_heading_without_moving_tree :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        a:=catalog_cache_test_editor(); defer destroy_catalog_tree_cache(&a.catalog_tree_cache)
        a.left_width=220; a.explore_only=true
        ctx:=&a.ui; ui.init(ctx,nil,nil); defer ui.destroy(ctx)
        ctx.text_width=proc(_:ui.Font,s:string)->i32 { return i32(len(s))*10 }
        ctx.text_height=proc(_:ui.Font)->i32 { return 20 }

        draw :: proc(a:^Editor,now:f64) -> (head:ui.Rect) {
            ctx:=&a.ui
            ui.begin(ctx,now=now); catalog_panel(a,600); ui.end(ctx)
            title:ui.Rect
            for cmd in ctx.commands {
                if text,ok:=cmd.variant.(ui.Command_Text); ok && text.str=="Source Explorer" {
                    title={text.pos.x,text.pos.y,ctx.text_width(text.font,text.str),ctx.text_height(text.font)}
                }
                if dot,ok:=cmd.variant.(ui.Command_Rect); ok && dot.color==ctx.style.colors[.ACCENT] {
                    r:=dot.rect
                    if title.w>0 && r.x>title.x+title.w && r.y>=title.y && r.y+r.h<=title.y+title.h { return r }
                }
            }
            return
        }
        testing.expect(t,draw(a,0).w==0)
        tree:=a.catalog_tree_area
        testing.expect(t,tree.h>0)
        scan:=e.Job{kind=.Scan}
        a.scan_job=&scan
        first:=draw(a,1)
        testing.expect(t,first.w>0)
        testing.expect_value(t,a.catalog_tree_area,tree)
        next:=draw(a,1.25)
        testing.expect(t,next.w>0 && next!=first)
        testing.expect_value(t,a.catalog_tree_area,tree)
        a.scan_job=nil
        testing.expect(t,draw(a,2).w==0)
        testing.expect_value(t,a.catalog_tree_area,tree)
    }

    @(test)
    explorer_guides_continue_through_expanded_files :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        a:=catalog_cache_test_editor(); defer destroy_catalog_tree_cache(&a.catalog_tree_cache)
        defer clear_catalog_tree_expansion(&a.catalog_expanded)
        ctx:=&a.ui; ui.init(ctx,nil,nil); defer ui.destroy(ctx)
        ctx.text_width=proc(_:ui.Font,s:string)->i32 { return i32(len(s))*7 }
        ctx.text_height=proc(_:ui.Font)->i32 { return 14 }
        a.view_mode=.Relationships
        file_key:=catalog_tree_path_key(.File,a.catalog.entries[1].source.file)

        for expanded in ([]bool{false,true,false}) {
            set_catalog_tree_expansion(&a.catalog_expanded,file_key,expanded)
            ui.begin(ctx)
            _=ui.begin_window(ctx,"Catalog",{0,0,250,250},{.NO_TITLE,.NO_SCROLL})
            catalog_tree_ui(a)
            ui.end_window(ctx); ui.end(ctx)

            body:=a.catalog_tree_area
            guide_x:=body.x+ctx.style.padding+CATALOG_TREE_DISCLOSURE_WIDTH/2
            guide_y:=body.y+ctx.style.padding
            // Project, two directories, a file, then its three declarations when expanded.
            expected:=[7]int{0,1,1,2,3,3,3}
            testing.expect_value(t,len(a.catalog_tree_cache.rows),7 if expanded else 4)
            for index in 0..<7 {
                count:=expected[index] if expanded || index<4 else 0
                for level in 0..<3 {
                    guide:=ui.Rect{guide_x+i32(level)*CATALOG_TREE_INDENT,guide_y+i32(index)*CATALOG_TREE_ROW_HEIGHT,1,CATALOG_TREE_ROW_HEIGHT}
                    found:=false
                    for item in ctx.commands {
                        if rect,ok:=item.variant.(ui.Command_Rect); ok && item.clip==body && rect.rect==guide && rect.color==ctx.style.colors[.BORDER] {
                            found=true; break
                        }
                    }
                    testing.expect_value(t,found,level<count)
                }
            }
        }
    }

    @(test)
    catalog_kind_checkbox_clicks_filter_the_cached_tree :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        a:=catalog_cache_test_editor(); defer destroy_catalog_tree_cache(&a.catalog_tree_cache)
        ctx:=&a.ui; ui.init(ctx,nil,nil); defer ui.destroy(ctx)
        ctx.text_width=proc(_:ui.Font,s:string)->i32 { return i32(len(s))*7 }
        ctx.text_height=proc(_:ui.Font)->i32 { return 14 }

        for step in ([]struct {click:string,shown:Catalog_Kinds,count:int}{
            {"",ALL_CATALOG_KINDS,4},
            {"All kinds",{},0},
            {"Procedure",{.Procedure},1},
            {"Type",{.Procedure,.Type},2},
            {"Procedure",{.Type},1},
            {"All kinds",ALL_CATALOG_KINDS,4},
        }) {
            if step.click!="" {
                found:=false
                for item in ctx.commands {
                    label,ok:=item.variant.(ui.Command_Text)
                    if !ok || label.str!=step.click { continue }
                    x,y:=label.pos.x+2,label.pos.y+2
                    ui.input_mouse_move(ctx,x,y); ui.input_mouse_down(ctx,x,y,.LEFT); ui.input_mouse_up(ctx,x,y,.LEFT)
                    found=true; break
                }
                testing.expect(t,found)
            }
            ui.begin(ctx)
            _=ui.begin_window(ctx,"Explorer",{0,0,220,240},{.NO_TITLE,.NO_SCROLL})
            catalog_kind_checkboxes(a)
            ui.end_window(ctx); ui.end(ctx)
            testing.expect(t,a.hidden_catalog_kinds==ALL_CATALOG_KINDS-step.shown)
            filtering:=step.shown!=ALL_CATALOG_KINDS
            testing.expect(t,catalog_tree_filtering(a)==filtering)
            matches:=cached_catalog_matches(a)
            testing.expect_value(t,len(matches),step.count)
            for index in matches { testing.expect(t,a.catalog.entries[index].kind in step.shown) }
            expanded:=&a.catalog_filter_expanded if filtering else &a.catalog_expanded
            catalog_cache_expect_tree_matches(t,a,expanded)
            if step.count==0 { testing.expect_value(t,len(a.catalog_tree_cache.rows),0) }
        }
    }

    @(test)
    catalog_cache_tracks_filters_and_relevant_annotations :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        a:=catalog_cache_test_editor(); defer destroy_catalog_tree_cache(&a.catalog_tree_cache)
        catalog_cache_expect_tree_matches(t,a,&a.catalog_expanded)
        append(&a.project.annotations,e.Annotation{key="alpha",favorite=false,tags="keep"})
        catalog_cache_expect_tree_matches(t,a,&a.catalog_expanded)
        testing.expect_value(t,a.catalog_tree_cache.match_builds,u64(1))
        text_set(&a.query,"cache.fmt")
        catalog_cache_expect_tree_matches(t,a,&a.catalog_filter_expanded)
        testing.expect_value(t,len(a.catalog_tree_cache.matches),1)
        testing.expect_value(t,a.catalog_tree_cache.matches[0],3)
        text_set(&a.query,""); a.favorite_only=true
        catalog_cache_expect_tree_matches(t,a,&a.catalog_filter_expanded)
        testing.expect_value(t,len(a.catalog_tree_cache.matches),0)
        a.project.annotations[0].favorite=true
        catalog_cache_expect_tree_matches(t,a,&a.catalog_filter_expanded)
        testing.expect_value(t,len(a.catalog_tree_cache.matches),1)
        a.favorite_only=false; text_set(&a.filter_tag,"keep")
        catalog_cache_expect_tree_matches(t,a,&a.catalog_filter_expanded)
        a.project.annotations[0].tags="other"
        catalog_cache_expect_tree_matches(t,a,&a.catalog_filter_expanded)
        testing.expect_value(t,len(a.catalog_tree_cache.matches),0)
        builds:=a.catalog_tree_cache.match_builds
        a.project.annotations[0].notes="An Explorer note does not change matching"
        _=cached_catalog_matches(a)
        testing.expect_value(t,a.catalog_tree_cache.match_builds,builds)
        testing.expect_value(t,a.catalog_tree_cache.hierarchy_builds,u64(1))
    }

    @(test)
    catalog_cache_splices_branches_and_projects_transient_reveals :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        a:=catalog_cache_test_editor(); defer destroy_catalog_tree_cache(&a.catalog_tree_cache)
        expanded:=&a.catalog_filter_expanded
        defer clear_catalog_tree_expansion(expanded)
        sibling:=a.catalog.entries[1]
        sibling.key="sibling"; sibling.name="sibling"
        sibling.source.file=e.join_path(sibling.package_path,"sibling.odin")
        append(&a.catalog.entries,sibling)
        first_file:=catalog_tree_path_key(.File,a.catalog.entries[1].source.file)

        text_set(&a.query,"cache")
        rows:=cached_catalog_tree(a,expanded,true)
        sibling_key:=rows[len(rows)-1].key
        for open in ([]bool{false,true,false}) {
            set_catalog_tree_expansion(expanded,first_file,open)
            catalog_cache_expect_tree_matches(t,a,expanded)
            rows=a.catalog_tree_cache.rows
            testing.expect(t,raw_data(rows[len(rows)-1].key)==raw_data(sibling_key),"Splicing preserves the unrelated leaf key")
        }

        text_set(&a.query,"sibling")
        hidden:=declaration_view_selection(&a.catalog.entries[1])
        rows=cached_catalog_tree(a,expanded,true,hidden,expanded)
        catalog_cache_expect_tree_matches(t,a,expanded,hidden)
        testing.expect_value(t,len(a.catalog_tree_cache.matches),1)
        for row in rows { testing.expect(t,row.label!="Beta" && row.label!="fmt") }

        other:=View_Selection{kind=.Container,container_kind=.File,path=e.join_path(a.root,"unindexed","scratch.odin")}
        _=cached_catalog_tree(a,expanded,true,other,expanded)
        catalog_cache_expect_tree_matches(t,a,expanded,other)
        catalog_cache_expect_tree_matches(t,a,expanded)
        testing.expect_value(t,a.catalog_tree_cache.hierarchy_builds,u64(1))
    }

    @(test)
    catalog_cache_reveals_shared_keys_by_exact_source :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        a:=catalog_cache_test_editor(); defer destroy_catalog_tree_cache(&a.catalog_tree_cache)
        expanded:=&a.catalog_filter_expanded
        defer clear_catalog_tree_expansion(expanded)
        original:=a.catalog.entries[3]
        other_file:=original
        other_file.source.file=e.join_path(original.package_path,"sibling.odin")
        other_offset:=original; other_offset.source.offset+=10
        append(&a.catalog.entries,other_file,other_offset,original)
        text_set(&a.query,"no matching import")

        for entry_index in ([]int{4,5,3}) {
            reveal:=declaration_view_selection(&a.catalog.entries[entry_index])
            rows:=cached_catalog_tree(a,expanded,true,reveal,expanded)
            leaves:=0
            for item in rows {
                if item.kind!=.Declaration { continue }
                leaves+=1
                testing.expect_value(t,item.entry_index,entry_index)
            }
            testing.expect_value(t,leaves,1)
        }
        testing.expect_value(t,a.catalog_tree_cache.hierarchy_builds,u64(1))
    }

    @(test)
    catalog_cache_keeps_empty_directories_and_detects_replaced_catalog_storage :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        a:=catalog_cache_test_editor(); defer destroy_catalog_tree_cache(&a.catalog_tree_cache)
        catalog_cache_expect_tree_matches(t,a,&a.catalog_expanded)
        clear(&a.catalog.entries)
        catalog_cache_expect_tree_matches(t,a,&a.catalog_expanded)
        testing.expect_value(t,len(a.catalog_tree_cache.matches),0)
        testing.expect_value(t,len(a.catalog_tree_cache.rows),3)
        found:=false
        for row in a.catalog_tree_cache.rows { if row.directory==e.join_path(a.root,"empty") { found=true } }
        testing.expect(t,found)
        testing.expect_value(t,a.catalog_tree_cache.hierarchy_builds,u64(2))
        text_set(&a.query,"missing")
        catalog_cache_expect_tree_matches(t,a,&a.catalog_filter_expanded)
        testing.expect_value(t,len(a.catalog_tree_cache.rows),0)
        text_set(&a.query,"")
        catalog_cache_expect_tree_matches(t,a,&a.catalog_expanded)
        testing.expect_value(t,len(a.catalog_tree_cache.rows),3)
        next:=new(e.Catalog); next.root=a.root
        append(&next.directories,a.root,e.join_path(a.root,"another"))
        a.catalog=next
        catalog_cache_expect_tree_matches(t,a,&a.catalog_expanded)
        testing.expect_value(t,len(a.catalog_tree_cache.rows),2)
    }

    @(test)
    catalog_cache_owns_strings_across_frame_resets_and_refresh :: proc(t:^testing.T) {
        arena,frame:mem.Dynamic_Arena
        mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        mem.dynamic_arena_init(&frame); defer mem.dynamic_arena_destroy(&frame)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        context.temp_allocator=mem.dynamic_arena_allocator(&frame)
        a:=catalog_cache_test_editor(); defer destroy_catalog_tree_cache(&a.catalog_tree_cache)
        source_file:=e.join_path(a.root,"src","cache-fixture.odin")
        set_catalog_tree_expansion(&a.catalog_expanded,catalog_tree_path_key(.File,source_file),true)
        rows:=cached_catalog_tree(a,&a.catalog_expanded,false)
        found:=false
        for row in rows { if row.label=="alpha" { found=true } }
        testing.expect(t,found)
        mem.dynamic_arena_free_all(&frame)
        rows=cached_catalog_tree(a,&a.catalog_expanded,false)
        found=false
        for row in rows { if row.label=="alpha" && row.key!="" { found=true } }
        testing.expect(t,found)
        testing.expect_value(t,a.catalog_tree_cache.hierarchy_builds,u64(1))
        invalidate_catalog_tree_cache(&a.catalog_tree_cache)
        // A new indexing job can reuse the old catalog address.
        a.catalog.entries[1].name="updated_alpha"
        rows=cached_catalog_tree(a,&a.catalog_expanded,false)
        found=false
        for row in rows { if row.label=="updated_alpha" { found=true } }
        testing.expect(t,found)
        testing.expect_value(t,a.catalog_tree_cache.match_builds,u64(2))
        testing.expect_value(t,a.catalog_tree_cache.hierarchy_builds,u64(2))
    }
}
