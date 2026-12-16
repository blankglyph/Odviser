package main

import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import e "../engine"
import ui "../ui"

when ODIN_TEST {
    @test
    documentation_follows_declarations_and_outline_without_changing_source :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=e.join_path(home,"original")
        testing.expect(t,os.make_directory_all(root)==nil)
        file:=e.join_path(root,"main.odin")
        src:=`package fixture
import log "core:fmt"
Item :: struct { id: int }
Other :: struct { id: int }
Choice :: enum { First, Second }
limit :: 12
counter: int
// Original comment
run :: proc() { local := limit; log.println(local) }
`
        testing.expect(t,os.write_entire_file(file,src)==nil)
        testing.expect(t,os.write_entire_file(e.join_path(root,"other.odin"),"package fixture\nimport log \"core:fmt\"\n")==nil)
        a:=workspace_source_open(t,home,root); defer switch_test_close(a)
        a.preferred_view_mode=.Source
        a.source_tab=DOCUMENTATION_TAB
        for &entry in a.catalog.entries {
            if entry.kind==.Package || !same_path(entry.source.file,file) { continue }
            select_catalog_declaration(a,&entry)
            target:=selected_documentation_target(a)
            testing.expect_value(t,target.name,entry.name)
            testing.expect_value(t,a.source_tab,DOCUMENTATION_TAB)
            testing.expect_value(t,documentation_text(a,target.key),"")
            set_documentation(a,target.key,e.cat("How to use ",entry.name))
            show_entire_source_file(a)
            testing.expect(t,a.source_view_content.whole_file && a.source_view_selection.kind==.Container)
            testing.expect_value(t,selected_documentation_target(a).key,target.key)
        }
        testing.expect_value(t,len(a.project.documentation),7)
        symbols:=a.source_outline.symbols[:]
        for s,i in symbols {
            source_outline_jump(a,i)
            target:=selected_documentation_target(a)
            if s.parent>=0 {
                testing.expect_value(t,documentation_text(a,target.key),"")
                set_documentation(a,target.key,target.name)
            } else {
                testing.expect_value(t,documentation_text(a,target.key),e.cat("How to use ",s.name))
            }
        }
        for &entry in a.catalog.entries {
            if entry.kind==.Import && !same_path(entry.source.file,file) {
                select_catalog_declaration(a,&entry)
                testing.expect_value(t,documentation_text(a,selected_documentation_target(a).key),"")
            }
        }
        select_catalog_container(a,.File,file)
        testing.expect_value(t,selected_documentation_target(a).key,"")
        source_outline_jump(a,source_outline_find(a.source_outline.symbols[:],"run"))
        run:=selected_documentation_target(a)
        key:=e.cat(a.catalog.root,"::run")
        e.annotation(&a.project,key).notes="Inspector note"
        testing.expect(t,a.dirty)
        a.document_compact_due=true; compact_document_if_due(a)
        testing.expect_value(t,documentation_text(a,run.key),"How to use run")
        testing.expect_value(t,save_editor(a),"")
        testing.expect_value(t,report_test_text(t,file),src)
        testing.expect(t,!strings.contains(report_test_text(t,e.project_path(root)),root))
        b:=workspace_source_open(t,home,root); defer switch_test_close(b)
        testing.expect_value(t,b.source_tab,DOCUMENTATION_TAB)
        testing.expect_value(t,selected_documentation_target(b).key,run.key)
        testing.expect_value(t,documentation_text(b,run.key),"How to use run")
        testing.expect_value(t,e.annotation(&b.project,key).notes,"Inspector note")

        // Moving a project and adding unrelated lines above a declaration do not change its identity.
        moved:=e.join_path(home,"copy")
        testing.expect(t,os.make_directory_all(e.metadata_dir(moved))==nil)
        testing.expect(t,os.copy_file(e.project_path(moved),e.project_path(root))==nil)
        path:=e.join_path(moved,"main.odin")
        testing.expect(t,os.write_entire_file(path,e.cat("// Extra line\n",src))==nil)
        c:=workspace_source_open(t,home,moved); defer switch_test_close(c)
        select_catalog_container(c,.File,path)
        for s,i in c.source_outline.symbols {
            source_outline_jump(c,i)
            target:=selected_documentation_target(c)
            expected:=target.name if s.parent>=0 else e.cat("How to use ",s.name)
            testing.expect_value(t,documentation_text(c,target.key),expected)
        }
    }

    @test
    documentation_panel_edits_only_the_current_symbol :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=e.join_path(home,"fixture")
        testing.expect(t,os.make_directory_all(root)==nil)
        file:=e.join_path(root,"main.odin")
        source:="package sample\nfirst :: proc() { local := 12; _ = local }\nsecond :: proc() { first() }\n"
        testing.expect(t,os.write_entire_file(file,source)==nil)
        a:=workspace_source_open(t,home,root); defer switch_test_close(a)
        select_catalog_container(a,.File,file)
        a.graph_workspace={0,0,650,200}
        for spans in a.source_view_highlights {
            for &span in spans { span.x=f32(span.start*7); span.width=f32((span.end-span.start)*7) }
        }
        frame :: proc(a:^Editor) {
            ui.begin(&a.ui)
            bottom_panel(a,1050,550)
            source_view_ui(a)
            ui.end(&a.ui)
        }
        frame(a)
        body:=ui.get_container(&a.ui,"Source view").body
        x:=body.x+60+a.ui.style.padding+3
        y:=body.y+a.ui.style.padding+SOURCE_VIEW_LINE_HEIGHT+3
        ui.input_mouse_move(&a.ui,x,y); ui.input_mouse_up(&a.ui,x,y,.RIGHT)
        frame(a)
        if !testing.expect(t,a.popup==.DocumentationMenu && selected_documentation_target(a).name=="first") { return }
        close_popup(a); show_documentation(a); frame(a)
        testing.expect(t,a.ui.focus_id!=0 && source_link_smoke_text(a,"Documentation"))
        ui.input_text(&a.ui,"First line"); frame(a)
        ui.input_key_down(&a.ui,.RETURN); ui.input_key_up(&a.ui,.RETURN); frame(a)
        ui.input_text(&a.ui,"Second line"); frame(a)
        first:=selected_documentation_target(a)
        testing.expect_value(t,documentation_text(a,first.key),"First line\nSecond line")
        testing.expect_value(t,documentation_action(a,first),"Edit documentation")
        source_outline_jump(a,1); frame(a)
        testing.expect(t,a.ui.focus_id==0 && !source_link_smoke_text(a,"First line"))
        a.protected_project=true
        set_documentation(a,first.key,"replaced")
        testing.expect_value(t,documentation_text(a,first.key),"First line\nSecond line")
        a.protected_project=false
        source_outline_jump(a,0); frame(a)
        testing.expect(t,source_link_smoke_text(a,"First line") && source_link_smoke_text(a,"Second line"))
        ensure_source_links(a)
        local:=a.source_links.targets[strings.last_index(source,"local")]
        if !testing.expect(t,local.name=="local") { return }
        source_follow_definition(a,local)
        target:=selected_documentation_target(a)
        testing.expect_value(t,target.name,"first.local")
        checkpoint(a)
        set_documentation(a,target.key,"Local variable")
        testing.expect(t,editor_history_step(a,false))
        testing.expect_value(t,documentation_text(a,target.key),"Local variable")
        source_follow_definition(a,a.source_links.targets[strings.last_index(source,"first")])
        testing.expect_value(t,selected_documentation_target(a).key,first.key)
        set_documentation(a,first.key,"")
        testing.expect(t,editor_history_step(a,true))
        testing.expect_value(t,len(a.project.documentation),1)
        testing.expect_value(t,documentation_text(a,target.key),"Local variable")
        testing.expect_value(t,documentation_action(a,first),"Add documentation")
        testing.expect_value(t,report_test_text(t,file),source)
    }

    @test
    documentation_markdown_toggle_preserves_unsaved_and_saved_text :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=e.join_path(home,"fixture")
        testing.expect(t,os.make_directory_all(root)==nil)
        file:=e.join_path(root,"main.odin")
        source:="package sample\nfirst :: proc() {}\nsecond :: proc() {}\n"
        testing.expect(t,os.write_entire_file(file,source)==nil)
        a:=workspace_source_open(t,home,root); defer switch_test_close(a)
        select_catalog_container(a,.File,file)
        source_outline_jump(a,0)
        a.source_tab=DOCUMENTATION_TAB
        a.bottom_height=270
        frame :: proc(a:^Editor) {
            ui.begin(&a.ui)
            bottom_panel(a,1200,720)
            ui.end(&a.ui)
        }
        click :: proc(t:^testing.T,a:^Editor,label:string) {
            for cmd in a.ui.commands {
                text,ok:=cmd.variant.(ui.Command_Text)
                if !ok || text.str!=label { continue }
                p:=text.pos+ui.Vec2{3,4}
                ui.input_mouse_move(&a.ui,p.x,p.y)
                ui.input_mouse_down(&a.ui,p.x,p.y,.LEFT)
                frame(a)
                ui.input_mouse_up(&a.ui,p.x,p.y,.LEFT)
                frame(a)
                return
            }
            testing.expect(t,false,label)
        }
        frame(a)
        testing.expect(t,!a.documentation_editing && source_link_smoke_text(a,"Edit"))
        click(t,a,"Edit")
        testing.expect(t,a.documentation_editing && a.ui.focus_id==a.documentation_id)
        markdown :: "## Result\n**Returns** a `bool`\n\n```Odin  example\n\tfirst(42)  // λ  \n```"
        ui.input_text(&a.ui,markdown); frame(a)
        key:=selected_documentation_target(a).key
        testing.expect_value(t,documentation_text(a,key),markdown)
        click(t,a,"Read")
        testing.expect(t,a.dirty && !a.documentation_editing && a.ui.focus_id!=a.documentation_id)
        testing.expect(t,source_link_smoke_text(a,"Result") && source_link_smoke_text(a,"Returns") &&
                         source_link_smoke_text(a,"bool") && !source_link_smoke_text(a,"## Result"))
        highlighted :: proc(a:^Editor) -> bool {
            for command in a.ui.commands {
                if text,ok:=command.variant.(ui.Command_Text); ok && text.str=="first" &&
                   text.font==ui.Font(SOURCE_VIEW_FONT_TAG) && text.color==source_highlight_color(.Procedure) { return true }
            }
            return false
        }
        testing.expect(t,highlighted(a))
        a.document_compact_due=true; compact_document_if_due(a); frame(a)
        testing.expect(t,highlighted(a))
        ui.input_text(&a.ui,"unwanted"); frame(a)
        click(t,a,"Edit")
        testing.expect(t,source_link_smoke_text(a,"## Result") && source_link_smoke_text(a,"**Returns** a `bool`") &&
                         source_link_smoke_text(a,"```Odin  example") && source_link_smoke_text(a,"\tfirst(42)  // λ  "))
        testing.expect_value(t,documentation_text(a,key),markdown)
        source_outline_jump(a,1); frame(a)
        testing.expect(t,!a.documentation_editing && !source_link_smoke_text(a,"Result"))
        source_outline_jump(a,0); frame(a)
        testing.expect(t,source_link_smoke_text(a,"Result"))
        click(t,a,"Save")
        testing.expect(t,!a.dirty)
        testing.expect_value(t,save_editor_workspace(a),"")
        b:=workspace_source_open(t,home,root); defer switch_test_close(b)
        frame(b)
        testing.expect_value(t,documentation_text(b,selected_documentation_target(b).key),markdown)
        testing.expect(t,!b.documentation_editing && source_link_smoke_text(b,"Result") && highlighted(b))
        b.protected_project=true
        frame(b); click(t,b,"Edit")
        testing.expect(t,!b.documentation_editing && source_link_smoke_text(b,"Returns"))
        testing.expect_value(t,report_test_text(t,file),source)
    }
}
