package main

import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:testing"
import "core:thread"
import "core:time"
import e "../engine"

Startup_Project_Selection :: struct { root:string, explore_only:bool }

RECENT_PROJECT_LIMIT :: 10
Recent_Projects :: [dynamic; RECENT_PROJECT_LIMIT]Startup_Project_Selection
Saved_Project_List :: struct { recent:[]Startup_Project_Selection }

decode_recent_projects :: proc(data:[]u8) -> (recent:Recent_Projects) {
    saved:Saved_Project_List
    if json.unmarshal(data,&saved,allocator=context.temp_allocator)!=nil { return }
    for choice in saved.recent {
        if os.is_absolute_path(choice.root) { append(&recent,choice) }
        if len(recent)==cap(recent) { break }
    }
    return
}

recent_with_first :: proc(recent:Recent_Projects,first:Startup_Project_Selection) -> (result:Recent_Projects) {
    context.allocator=context.temp_allocator
    append(&result,first)
    for choice in recent {
        if same_path(choice.root,first.root) { continue }
        append(&result,choice)
        if len(result)==cap(result) { break }
    }
    return
}

startup_project_path :: proc(settings_root:string) -> string {
    return e.join_path(settings_root,"recent-projects.json")
}

recent_folder_missing :: proc(root:string) -> bool {
    info,err:=os.stat(root,context.temp_allocator)
    // A permission or I/O error isn't evidence that the folder is gone.
    return err==.Not_Exist || err==nil && info.type!=.Directory && info.type!=.Undetermined
}

prune_recent_projects :: proc(recent:Recent_Projects) -> (kept:Recent_Projects) {
    for choice in recent {
        if !recent_folder_missing(choice.root) { append(&kept,choice) }
    }
    return
}

read_recent_projects :: proc(settings_root:string) -> Recent_Projects {
    if settings_root=="" { return {} }
    path:=startup_project_path(settings_root)
    if e.validate_plain_path(path)!="" { return {} }
    data,err:=os.read_entire_file(path,context.temp_allocator)
    if err!=nil { return {} }
    return prune_recent_projects(decode_recent_projects(data))
}

cache_recent_projects :: proc(a:^Editor,choices:Recent_Projects) {
    merged:=choices
    // Keep stable session strings for the dropdown; only new paths need a copy.
    for &item in merged {
        reused:=false
        for known in a.recent_projects {
            if known==item { item=known; reused=true; break }
        }
        if !reused { item.root=strings.clone(item.root) }
    }
    a.recent_projects=merged
}

default_startup_project :: proc(local_root:string) -> string {
    demo:=e.join_path(local_root,"examples","demo")
    if os.is_directory(demo) && e.validate_plain_path(demo)=="" { return strings.clone(demo) }
    return strings.clone(local_root)
}

// Explorer launches inherit build/ as their working directory. Restore a
// deliberate project choice instead of indexing generated test directories.
// Missing, invalid or deleted choices fall back to the included small demo.
restore_startup_project :: proc(a:^Editor) -> bool {
    a.root=default_startup_project(a.local_root)
    a.explore_only=false
    if startup_run_is_automated(a) { return false }
    recent:=read_recent_projects(a.settings_root)
    cache_recent_projects(a,recent)
    for choice in recent {
        if validate_project_open(choice.root)!="" { continue }
        a.root=strings.clone(choice.root)
        return true
    }
    return false
}

startup_uses_smoke_fixture :: proc(a:^Editor) -> bool {
    return a.interaction_smoke || a.operator_smoke || a.variable_smoke || a.string_smoke || a.read_address_smoke ||
        a.declaration_smoke || a.sidebar_smoke || a.view_preference_smoke || a.source_view_smoke || a.type_view_smoke || a.import_view_smoke || a.branch_smoke ||
        a.store_folding_smoke || a.store_sidebar_smoke || a.parameter_inputs_smoke || a.literals_smoke ||
        a.explorer_smoke
}

startup_run_is_automated :: proc(a:^Editor) -> bool {
    return startup_uses_smoke_fixture(a) || a.exploration_smoke || a.smoke_frames!=0 || a.screenshot!="" ||
        a.profile.count!=0 || a.profile.output!="" || a.profile.procedure!=""
}

remember_startup_project :: proc(a:^Editor) -> string {
    if a.protected_project { return "" }
    choice:=Startup_Project_Selection{root=a.root,explore_only=a.explore_only}
    a.recent_projects=recent_with_first(a.recent_projects,choice)
    return update_project_history(a,choice)
}

refresh_recent_projects :: proc(a:^Editor) {
    kept:=prune_recent_projects(a.recent_projects)
    if len(kept)==len(a.recent_projects) { return }
    a.recent_projects=kept
    if err:=update_project_history(a); err!="" { fmt.eprintln(err) }
}

// Re-read under the lock so a cleanup never overwrites another window's
// additions or promotes this window's project ahead of a newer selection.
update_project_history :: proc(a:^Editor,first:Maybe(Startup_Project_Selection)=nil) -> string {
    if a.protected_project || a.settings_root=="" || startup_run_is_automated(a) { return "" }
    path:=startup_project_path(a.settings_root); lock_path:=e.cat(path,".lock")
    for output in ([]string{path,lock_path}) {
        if err:=e.validate_plain_path(output); err!="" { return err }
    }
    if err:=os.make_directory_all(filepath.dir(path)); err!=nil && !os.is_directory(filepath.dir(path)) { return fmt.aprintf("Cannot create startup settings directory: %v",err) }
    file,err:=os.open(lock_path,{.Read,.Write,.Create})
    if err!=nil { return fmt.aprintf("Cannot open project history: %v",err) }
    defer os.close(file)
    if !e.lock_metadata_file(file) { return "Cannot lock project history" }
    previous,read_error:=os.read_entire_file(path,context.temp_allocator)
    disk:Recent_Projects
    if read_error==nil { disk=decode_recent_projects(previous) }
    else if os.exists(path) { return fmt.aprintf("Cannot read project history: %v",read_error) }
    merged:=prune_recent_projects(disk)
    if choice,ok:=first.?; ok { merged=recent_with_first(merged,choice) }
    else if len(merged)==len(disk) { return "" }
    cache_recent_projects(a,merged)
    data,encode_error:=json.marshal(Saved_Project_List{merged[:]}, {pretty=true},allocator=context.temp_allocator)
    if encode_error!=nil { return "Cannot encode project history" }
    if read_error==nil && string(previous)==string(data) { return "" }
    return e.write_metadata_file(path,data)
}

when ODIN_TEST {
    @test
    bundled_sources_save_metadata_beside_read_only_source :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        local:=test_project_path(t)
        example:=e.join_path(local,"examples","demo")
        demo:=e.join_path(local,"demos","control-flow")
        source_text :: "package fixture\nmain :: proc() {}\n"
        for root in ([]string{example,demo}) {
            if !testing.expect(t,os.make_directory_all(root)==nil) { return }
            if !testing.expect(t,os.write_entire_file(e.join_path(root,"main.odin"),source_text)==nil) { return }
        }

        a:=new(Editor); a.local_root=local; a.settings_root=e.join_path(local,"settings")
        mem.dynamic_arena_init(&a.view_arena); defer mem.dynamic_arena_destroy(&a.view_arena)
        mem.dynamic_arena_init(&a.generated_arena); defer mem.dynamic_arena_destroy(&a.generated_arena)
        defer release_document_arena(a)
        defer { e.destroy_job(a.index_job); e.release_project_root(&a.persistence.owner); e.destroy_syntax_store(&a.syntax_store); delete(a.status_owned,runtime.heap_allocator()) }
        if !testing.expect(t,!restore_startup_project(a) && same_path(a.root,example) && prepare_editor_project(a)=="") { return }
        testing.expect(t,a.explore_only && same_path(a.root,example))
        e.annotation(&a.project,"main").notes="A local note"
        testing.expect(t,save_editor(a,include_workspace=false)=="" && os.exists(e.project_path(example)))

        if !testing.expect(t,open_project_directory(a,demo),a.status) { return }
        testing.expect(t,a.explore_only && a.project.exploration_source==".")
        saved:=read_recent_projects(a.settings_root)
        testing.expect(t,len(saved)==1 && same_path(saved[0].root,demo))
        testing.expect(t,!generate_project(a,true))
        start_compiler(a,.Build,true)
        testing.expect(t,a.process_job==nil)
        testing.expect(t,save_editor(a,include_workspace=false)=="")

        for root in ([]string{example,demo}) {
            output:=e.join_path(root,"new.odin")
            testing.expect(t,!os.exists(output) && os.is_directory(e.metadata_dir(root)))
        }
    }

    expect_source_marker :: proc(t:^testing.T,catalog:^e.Catalog,source,marker:string) {
        testing.expectf(t,same_path(catalog.root,source),"Indexed %s, expected %s",catalog.root,source)
        entry:=e.catalog_entry(catalog,e.cat(e.canonical_path(source),"::",marker))
        testing.expect(t,entry!=nil && same_path(entry.source.file,e.join_path(source,"marker.odin")))
    }

    expect_selected_catalog :: proc(t:^testing.T,a:^Editor,source,marker:string) {
        if !testing.expect(t,a.index_job!=nil) { return }
        for _ in 0..<2000 { if e.job_done(a.index_job) { break }; time.sleep(time.Millisecond) }
        if !testing.expect(t,e.job_done(a.index_job) && a.index_job.exit_code==0) { return }
        expect_source_marker(t,&a.index_job.catalog,source,marker)
    }

    expect_cli_catalog :: proc(t:^testing.T,folder,source,marker:string) {
        catalog,err:=inspect_project_catalog(folder)
        if testing.expect(t,err=="",err) { expect_source_marker(t,&catalog,source,marker) }
    }

    @test
    project_picker_and_startup_index_the_selected_source :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        fixture:=test_project_path(t)
        local:=e.join_path(fixture,"Odviser"); translator:=e.join_path(fixture,"first-project")
        game:=e.join_path(fixture,"second-project")
        for dir in ([]string{local,translator,game,e.join_path(game,"levels")}) {
            if !testing.expect(t,os.make_directory_all(dir)==nil) { return }
        }
        testing.expect(t,os.write_entire_file(e.join_path(translator,"marker.odin"),"package translator\nTranslator_Marker :: 1\n")==nil)
        testing.expect(t,os.write_entire_file(e.join_path(game,"marker.odin"),"package game\nGame_Marker :: 2\n")==nil)
        when !PROJECT_AUTHORING_ENABLED {
            access_json:string="{\"writable\":true}"
            for root in ([]string{local,translator}) {
                access:=project_access_path(root)
                if !testing.expect(t,e.write_metadata_file(access,transmute([]u8)access_json)=="") { return }
                testing.expect(t,read_project_access(root).writable && project_requires_exploration(root))
            }
        }
        a:=new(Editor); a.local_root=local; a.settings_root=e.join_path(fixture,"settings"); a.root=local
        mem.dynamic_arena_init(&a.view_arena); defer mem.dynamic_arena_destroy(&a.view_arena)
        mem.dynamic_arena_init(&a.generated_arena); defer mem.dynamic_arena_destroy(&a.generated_arena)
        defer release_document_arena(a)
        defer { e.destroy_job(a.index_job); e.release_project_root(&a.persistence.owner); e.destroy_syntax_store(&a.syntax_store); delete(a.status_owned,runtime.heap_allocator()) }
        if !testing.expect(t,prepare_editor_project(a)=="" && a.explore_only && same_path(a.root,local)) { return }
        if !testing.expect(t,open_project_directory(a,game),a.status) { return }
        expect_selected_catalog(t,a,game,"Game_Marker")
        testing.expect(t,a.explore_only && same_path(a.root,game))
        if !testing.expect(t,open_project_directory(a,translator),a.status) { return }
        expect_selected_catalog(t,a,translator,"Translator_Marker")
        game_cache:=e.join_path(game,".odviser","cache","index.bin")
        translator_cache:=e.join_path(translator,".odviser","cache","index.bin")
        testing.expect(t,os.exists(game_cache) && os.exists(translator_cache))
        testing.expect(t,!os.exists(e.project_cache_dir(local)) && !os.exists(e.project_cache_dir(a.settings_root)))
        // CLI inspection must stay read-only even on a cold project.
        if !testing.expect(t,os.remove_all(e.project_cache_dir(translator))==nil) { return }
        expect_cli_catalog(t,translator,translator,"Translator_Marker")
        testing.expect(t,!os.exists(e.project_cache_dir(translator)) && os.exists(game_cache))
        expect_cli_catalog(t,game,game,"Game_Marker")
        testing.expect(t,a.explore_only && same_path(a.root,translator))
        when !PROJECT_AUTHORING_ENABLED {
            testing.expect(t,!main_menu_enabled(a,.ProjectAccess))
            main_menu_run(a,.ProjectAccess)
            testing.expect(t,a.explore_only && read_project_access(translator).writable,"The disabled command preserves the project setting")
        }
        e.destroy_job(a.index_job); a.index_job=nil; e.release_project_root(&a.persistence.owner)
        if !testing.expect(t,restore_startup_project(a) && prepare_editor_project(a)=="") { return }
        refresh_index(a); expect_selected_catalog(t,a,translator,"Translator_Marker")
        testing.expect(t,os.exists(translator_cache) && os.exists(game_cache))
        missing:=e.join_path(translator,"levels"); previous_job:=a.index_job
        testing.expect(t,!open_project_directory(a,missing) && strings.contains(a.status,missing))
        testing.expect(t,a.index_job==previous_job && same_path(a.index_job.catalog.root,translator))
        _,err:=inspect_project_catalog(missing); testing.expect(t,strings.contains(err,missing))
        testing.expect(t,!os.exists(e.project_path(game)) && !os.exists(missing))
    }

    @test
    exploration_switch_saves_each_catalog_in_its_project :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        fixture:=test_project_path(t)
        local:=e.join_path(fixture,"application")
        first:=e.join_path(fixture,"project-a")
        second:=e.join_path(fixture,"project-b")
        for dir in ([]string{first,second}) { if !testing.expect(t,os.make_directory_all(dir)==nil) { return } }
        testing.expect(t,os.write_entire_file(e.join_path(second,"first.odin"),"package fixture\nfirst :: 1\n")==nil)

        a:=new(Editor); a.local_root=local; a.settings_root=e.join_path(fixture,"settings"); a.root=first
        mem.dynamic_arena_init(&a.view_arena); defer mem.dynamic_arena_destroy(&a.view_arena)
        mem.dynamic_arena_init(&a.generated_arena); defer mem.dynamic_arena_destroy(&a.generated_arena)
        defer release_document_arena(a)
        defer { e.destroy_job(a.index_job); e.release_project_root(&a.persistence.owner) }
        defer delete(a.status_owned,runtime.heap_allocator())
        if !testing.expect(t,prepare_editor_project(a)=="" && same_path(a.root,first)) { return }
        if !testing.expect(t,open_project_directory(a,second) && same_path(a.root,second),a.status) { return }
        catalog_path:=e.join_path(e.metadata_dir(second),"catalog.json")
        e.annotation(&a.project,"main").notes="newer note"
        thread.join(a.index_job.worker)
        a.catalog=&a.index_job.catalog
        main_menu_run(a,.Save)
        await_catalog_export(t,a)
        if !testing.expect(t,a.pending_catalog_root=="" && a.status=="Workspace and source catalog saved",a.status) { return }
        current,_:=os.read_entire_file(catalog_path,context.allocator); decoded:Exploration_Report
        testing.expect(t,json.unmarshal(current,&decoded)==nil && decoded.format_version==CATALOG_EXPORT_VERSION &&
                         decoded.file_count==1 && decoded.source_root==e.canonical_path(second))

        {
            // Save during indexing keeps the existing catalog until the new one is ready.
            index_job:=a.index_job
            defer { a.index_job=index_job }
            indexing:=e.Job{root=second,kind=.Index}
            a.index_job=&indexing
            a.catalog=nil
            e.annotation(&a.project,"main").notes="note saved while indexing"
            main_menu_run(a,.Save)
            if !testing.expect(t,a.pending_catalog_root==a.root && !a.dirty,a.status) { return }
            layout,layout_err:=e.load_project_file(e.exploration_project_path(second))
            testing.expect(t,layout_err=="" && e.annotation(&layout,"main").notes=="note saved while indexing")
            unchanged,_:=os.read_entire_file(catalog_path,context.allocator)
            testing.expect(t,string(unchanged)==string(current))
            testing.expect(t,os.write_entire_file(e.join_path(second,"second.odin"),"package fixture\nsecond :: 2\n")==nil)
            indexing.catalog=e.build_catalog(second,&a.project.config)
            indexing.preview_ready=true; a.catalog=&indexing.catalog
            service_pending_catalog_save(a)
            await_catalog_export(t,a)
            testing.expect(t,a.pending_catalog_root=="" && a.status=="Workspace and source catalog saved")
            current,_=os.read_entire_file(catalog_path,context.allocator)
            testing.expect(t,json.unmarshal(current,&decoded)==nil && decoded.file_count==2)
        }
        testing.expect(t,!os.exists(e.join_path(second,"catalog.json")) && !os.exists(e.metadata_dir(first)))
        if !testing.expect(t,open_project_directory(a,first) && open_project_directory(a,second)) { return }
        testing.expect(t,same_path(a.root,second) && e.annotation(&a.project,"main").notes=="note saved while indexing")
        reopened,_:=os.read_entire_file(catalog_path,context.allocator)
        testing.expect(t,string(reopened)==string(current),"Reopening the project keeps the saved catalog")
        b:=new(Editor); b.local_root=local; b.settings_root=a.settings_root
        defer e.release_project_root(&b.persistence.owner)
        testing.expect(t,restore_startup_project(b) && prepare_editor_project(b)=="" && same_path(b.root,second))
    }

    @test
    startup_automated_runs_preserve_project_choice :: proc(t:^testing.T) {
        a:=new(Editor); defer free(a)
        testing.expect(t,!startup_run_is_automated(a))
        flags:=[]^bool{&a.interaction_smoke,&a.operator_smoke,&a.variable_smoke,&a.string_smoke,&a.read_address_smoke,
            &a.declaration_smoke,&a.sidebar_smoke,&a.view_preference_smoke,&a.source_view_smoke,&a.type_view_smoke,&a.import_view_smoke,&a.branch_smoke,
            &a.store_folding_smoke,&a.store_sidebar_smoke,&a.parameter_inputs_smoke,&a.literals_smoke,
            &a.explorer_smoke,&a.exploration_smoke}
        for flag in flags { flag^=true; testing.expect(t,startup_run_is_automated(a)); flag^=false }
        a.smoke_frames=1; testing.expect(t,startup_run_is_automated(a)); a.smoke_frames=0
        a.profile.count=1; testing.expect(t,startup_run_is_automated(a)); a.profile.count=0
        a.profile.output="profile.json"; testing.expect(t,startup_run_is_automated(a)); a.profile.output=""
        a.profile.procedure="main"; testing.expect(t,startup_run_is_automated(a)); a.profile.procedure=""
        a.screenshot="capture.png"; testing.expect(t,startup_run_is_automated(a))
    }

    @test
    exploration_resets_an_absolute_owner_on_save :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        root:=test_project_path(t)
        layout:=e.new_project(); layout.exploration_source=e.join_path(test_project_path(t),"moved-from")
        e.annotation(&layout,"main").notes="kept after the move"
        if !testing.expect(t,e.write_project_file(e.join_path(e.metadata_dir(root),"layout.json"),&layout)=="") { return }
        p,err:=load_exploration_workspace(root)
        testing.expect(t,err=="" && p.exploration_source=="." && len(p.annotations)==0,err)
        selection,_:=e.resolve_exploration(root)
        testing.expect(t,selection.revision.reset)
        e.annotation(&p,"main").notes="new note"
        testing.expect_value(t,e.save_exploration_project(root,&p,&selection.revision),"")
        saved,msg:=load_exploration_workspace(root)
        testing.expect(t,!selection.revision.reset && msg=="" && e.annotation(&saved,"main").notes=="new note")
    }

    @test
    recent_projects_drop_missing_folders_without_reordering_other_sessions :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t)
        first,second:=e.join_path(home,"first"),e.join_path(home,"second")
        moved,deleted:=e.join_path(home,"moved"),e.join_path(home,"deleted")
        a,b:=new(Editor),new(Editor)
        a.settings_root=e.join_path(home,"settings"); b.settings_root=a.settings_root; b.local_root=home
        for root in ([]string{first,second,moved,deleted}) {
            if !testing.expect(t,os.make_directory_all(root)==nil) { return }
            a.root=root
            if !testing.expect_value(t,remember_startup_project(a),"") { return }
        }
        renamed:=e.join_path(home,"renamed")
        if !testing.expect(t,os.rename(moved,renamed)==nil && os.remove(deleted)==nil) { return }
        if !testing.expect(t,restore_startup_project(b) && b.root==second && len(b.recent_projects)==2) { return }
        testing.expect(t,b.recent_projects[1].root==first)
        if !testing.expect_value(t,remember_startup_project(b),"") { return }
        path:=startup_project_path(a.settings_root)
        saved,_:=os.read_entire_file(path,context.temp_allocator)
        testing.expect(t,!strings.contains(string(saved),"deleted") && !strings.contains(string(saved),"moved"))

        // A second editor opens the renamed folder while this menu is cached.
        a.root=renamed
        if !testing.expect_value(t,remember_startup_project(a),"") { return }
        if !testing.expect(t,os.remove(first)==nil && os.write_entire_file(first,"now a file")==nil) { return }
        open_main_menu(b,.File,true)
        for item in b.recent_projects { testing.expect(t,item.root!=first) }
        saved,_=os.read_entire_file(path,context.temp_allocator)
        recent:=decode_recent_projects(saved)
        testing.expect(t,len(recent)==2 && recent[0].root==renamed && recent[1].root==second)
    }

    @test
    startup_project_persistence_round_trip_and_automated_guards :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        fixture:=test_project_path(t)
        local:=e.join_path(fixture,"application")
        first,second:=e.join_path(local,"projects","first"),e.join_path(local,"projects","second")
        source:=e.join_path(fixture,"read-only-source")
        settings:=e.join_path(fixture,"settings")
        for path in ([]string{local,first,second,source,settings}) {
            if !testing.expect(t,os.make_directory_all(path)==nil) { return }
        }
        source_marker:=e.join_path(source,"source-marker.txt")
        if !testing.expect(t,os.write_entire_file(source_marker,"untouched source")==nil) { return }
        a,b:=new(Editor),new(Editor)
        a.local_root=local; b.local_root=local; a.settings_root=settings; b.settings_root=settings
        testing.expect(t,!restore_startup_project(b) && same_path(b.root,local),"Missing selection uses the local root when no demo exists")
        demo:=e.join_path(local,"examples","demo")
        if !testing.expect(t,os.make_directory_all(demo)==nil) { return }
        testing.expect(t,!restore_startup_project(b) && same_path(b.root,demo),"Missing selection prefers the included demo")

        a.root=first
        if !testing.expect(t,remember_startup_project(a)=="") { return }
        preference:=startup_project_path(settings)
        testing.expect(t,os.exists(preference) && !os.exists(e.join_path(local,"build","last-project.json")) && !os.exists(e.metadata_dir(settings)))
        testing.expect(t,restore_startup_project(b) && same_path(b.root,first) && !b.explore_only)
        original,read_error:=os.read_entire_file(preference,context.allocator)
        if !testing.expect(t,read_error==nil) { return }
        a.root=second
        a.smoke_frames=10; testing.expect(t,remember_startup_project(a)==""); a.smoke_frames=0
        a.profile.count=10; testing.expect(t,remember_startup_project(a)==""); a.profile.count=0
        a.explorer_smoke=true; testing.expect(t,remember_startup_project(a)==""); a.explorer_smoke=false
        after_automated,after_error:=os.read_entire_file(preference,context.allocator)
        testing.expect(t,after_error==nil && string(after_automated)==string(original),"Smoke and profile runs preserve the saved bytes")
        testing.expect(t,restore_startup_project(b) && same_path(b.root,first))

        if !testing.expect(t,remember_startup_project(a)=="") { return }
        testing.expect(t,restore_startup_project(b) && same_path(b.root,second),"Saving again replaces existing JSON on this platform")
        testing.expect(t,!os.exists(e.cat(preference,".tmp")))
        a.root=source; a.explore_only=true
        if !testing.expect(t,remember_startup_project(a)=="") { return }
        testing.expect(t,restore_startup_project(b) && same_path(b.root,source))
        data,_:=os.read_entire_file(preference,context.temp_allocator)
        recent:=decode_recent_projects(data)
        testing.expect(t,len(b.recent_projects)==3 && slice.equal(b.recent_projects[:],recent[:]),"A fresh launch restores the entire menu")
        if testing.expect(t,len(recent)==3) {
            testing.expect(t,recent[0].root==source && recent[0].explore_only)
            testing.expect(t,recent[1].root==second && recent[2].root==first)
            recent=recent_with_first(recent,recent[2]); testing.expect(t,len(recent)==3 && recent[0].root==first)
            for i in 0..<RECENT_PROJECT_LIMIT+2 {
                recent=recent_with_first(recent,Startup_Project_Selection{root=e.join_path(local,fmt.aprintf("project-%d",i))})
            }
            testing.expect(t,len(recent)==RECENT_PROJECT_LIMIT && same_path(recent[len(recent)-1].root,e.join_path(local,"project-2")))
        }
        marker,marker_error:=os.read_entire_file(source_marker,context.allocator)
        testing.expect(t,marker_error==nil && string(marker)=="untouched source" && !os.exists(e.project_path(source)) &&
            !os.exists(e.join_path(source,"build")),"Remembering exploration never writes into its source tree")

        if !testing.expect(t,os.write_entire_file(preference,"invalid JSON")==nil) { return }
        defer e.release_project_root(&b.persistence.owner)
        testing.expect(t,!restore_startup_project(b) && prepare_editor_project(b)=="" && same_path(b.root,demo) && b.explore_only,"Invalid saved JSON returns to the read-only demo")
    }
}
