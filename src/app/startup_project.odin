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
import "core:time"
import e "../engine"

Startup_Project_Selection :: struct {
    format_version:int,
    root,workspace_root:string,
    explore_only:bool,
}

RECENT_PROJECT_LIMIT :: 10
Recent_Projects :: [dynamic; RECENT_PROJECT_LIMIT]Startup_Project_Selection
Saved_Project_List :: struct { format_version:int, recent:[]Startup_Project_Selection }

decode_recent_projects :: proc(local_root:string,data:[]u8) -> (recent:Recent_Projects) {
    saved:Saved_Project_List
    if json.unmarshal(data,&saved,allocator=context.temp_allocator)==nil && saved.format_version==2 {
        for choice in saved.recent {
            if startup_project_shape_valid(choice) { append(&recent,normalize_startup_project(local_root,choice)) }
            if len(recent)==cap(recent) { break }
        }
    } else {
        // Version one stored a single selection at the top level.
        last:Startup_Project_Selection
        if json.unmarshal(data,&last,allocator=context.temp_allocator)==nil && startup_project_shape_valid(last) {
            append(&recent,normalize_startup_project(local_root,last))
        }
    }
    return
}

recent_with_first :: proc(recent:Recent_Projects,first:Startup_Project_Selection) -> (result:Recent_Projects) {
    context.allocator=context.temp_allocator
    append(&result,first)
    for choice in recent {
        if choice.explore_only==first.explore_only {
            if same_path(choice.root,first.root) { continue }
        }
        append(&result,choice)
        if len(result)==cap(result) { break }
    }
    return
}

startup_project_path :: proc(local_root:string) -> string {
    return e.join_path(local_root,"build","last-project.json")
}

startup_project_shape_valid :: proc(choice:Startup_Project_Selection) -> bool {
    if choice.format_version<1 || choice.format_version>e.SOURCE_LOCATION_VERSION || choice.root=="" || !os.is_absolute_path(choice.root) { return false }
    if choice.explore_only { return choice.workspace_root!="" && os.is_absolute_path(choice.workspace_root) }
    return choice.workspace_root==""
}

normalize_startup_project :: proc(local_root:string,saved:Startup_Project_Selection) -> Startup_Project_Selection {
    choice:=saved
    if startup_project_shape_valid(choice) && choice.explore_only && !uses_detached_workspace(local_root,choice.root,choice.workspace_root) {
        choice.workspace_root=""
        choice.explore_only=false
    }
    return choice
}

startup_project_selection_valid :: proc(local_root:string,choice:Startup_Project_Selection) -> bool {
    if !startup_project_shape_valid(choice) || !os.is_directory(choice.root) { return false }
    if e.validate_plain_path(choice.root)!="" { return false }
    if choice.explore_only { return e.validate_exploration_workspace(local_root,choice.root,choice.workspace_root)=="" }
    return true
}

read_recent_projects :: proc(local_root:string) -> Recent_Projects {
    path:=startup_project_path(local_root)
    if e.validate_local_output(local_root,path)!="" { return {} }
    data,err:=os.read_entire_file(path,context.temp_allocator)
    if err!=nil { return {} }
    return decode_recent_projects(local_root,data)
}

cache_recent_projects :: proc(a:^Editor,choices:Recent_Projects) {
    merged:=choices
    // Keep stable session strings for the dropdown; only new paths need a copy.
    for &item in merged {
        reused:=false
        for known in a.recent_projects {
            if known==item { item=known; reused=true; break }
        }
        if !reused { item.root=strings.clone(item.root); item.workspace_root=strings.clone(item.workspace_root) }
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
    a.explore_only=false; a.workspace_root=""
    recent:=read_recent_projects(a.local_root)
    if !startup_run_is_automated(a) { cache_recent_projects(a,recent) }
    if len(recent)==0 { return false }
    choice:=recent[0]
    if !startup_project_selection_valid(a.local_root,choice) { return false }
    a.root=strings.clone(choice.root)
    a.workspace_root=strings.clone(workspace_for_selection(a,choice))
    a.explore_only=uses_detached_workspace(a.local_root,a.root,a.workspace_root)
    return true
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
    choice:=Startup_Project_Selection{format_version=e.SOURCE_LOCATION_VERSION,root=a.root}
    // Remember custom workspace locations. Access is resolved again on open.
    if uses_detached_workspace(a.local_root,a.root,a.workspace_root) {
        choice.explore_only=true; choice.workspace_root=a.workspace_root
    }
    if !startup_project_selection_valid(a.local_root,choice) { return "Cannot remember an invalid project selection" }
    // Current roots belong to the editor session. Tests keep their own in-memory history.
    a.recent_projects=recent_with_first(a.recent_projects,choice)
    if startup_run_is_automated(a) { return "" }
    path:=startup_project_path(a.local_root); temporary:=e.cat(path,".tmp"); lock_path:=e.cat(path,".lock")
    for output in ([]string{filepath.dir(path),path,temporary,lock_path}) {
        if err:=e.validate_local_output(a.local_root,output); err!="" { return err }
    }
    if err:=os.make_directory_all(filepath.dir(path)); err!=nil && !os.is_directory(filepath.dir(path)) { return fmt.aprintf("Cannot create startup settings directory: %v",err) }
    file,err:=os.open(lock_path,{.Read,.Write,.Create})
    if err!=nil { return fmt.aprintf("Cannot open project history: %v",err) }
    defer os.close(file)
    if !e.lock_metadata_file(file) { return "Cannot lock project history" }
    previous,read_error:=os.read_entire_file(path,context.temp_allocator)
    disk:Recent_Projects
    if read_error==nil { disk=decode_recent_projects(a.local_root,previous) }
    else if os.exists(path) { return fmt.aprintf("Cannot read project history: %v",read_error) }
    merged:=recent_with_first(disk,choice)
    cache_recent_projects(a,merged)
    data,encode_error:=json.marshal(Saved_Project_List{2,merged[:]}, {pretty=true},allocator=context.temp_allocator)
    if encode_error!=nil { return "Cannot encode project history" }
    if read_error==nil && string(previous)==string(data) { return "" }
    if err:=os.write_entire_file(temporary,data); err!=nil { return fmt.aprintf("Cannot remember the startup project: %v",err) }
    if err:=os.rename(temporary,path); err!=nil { return fmt.aprintf("Cannot replace the startup project selection: %v",err) }
    return ""
}

when ODIN_TEST {
    @test
    bundled_sources_open_read_only_with_detached_workspaces :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        local:=e.join_path(odviser_home(),"build","startup-project-tests",fmt.aprintf("bundled-%d-%d",os.get_pid(),time.now()._nsec))
        example:=e.join_path(local,"examples","demo")
        demo:=e.join_path(local,"demos","control-flow")
        source_text :: "package fixture\nmain :: proc() {}\n"
        for root in ([]string{example,demo}) {
            if !testing.expect(t,os.make_directory_all(root)==nil) { return }
            if !testing.expect(t,os.write_entire_file(e.join_path(root,"main.odin"),source_text)==nil) { return }
        }

        a:=new(Editor); a.local_root=local
        mem.dynamic_arena_init(&a.view_arena); defer mem.dynamic_arena_destroy(&a.view_arena)
        mem.dynamic_arena_init(&a.generated_arena); defer mem.dynamic_arena_destroy(&a.generated_arena)
        defer release_document_arena(a)
        defer { e.destroy_job(a.index_job); e.destroy_syntax_store(&a.syntax_store); delete(a.status_owned,runtime.heap_allocator()) }
        if !testing.expect(t,!restore_startup_project(a) && same_path(a.root,example) && prepare_editor_project(a)=="") { return }
        testing.expect(t,a.explore_only && e.path_is_within(e.join_path(local,"build"),a.workspace_root))
        e.annotation(&a.project,"main").notes="A local note"
        testing.expect(t,save_editor(a,include_workspace=false)=="" && os.exists(e.project_path(a.workspace_root)))

        previous:=Startup_Project_Selection{format_version=1,root=demo}
        if !testing.expect(t,open_project_directory(a,demo,&previous),a.status) { return }
        testing.expect(t,a.explore_only && same_path(a.project.exploration_source,demo))
        testing.expect(t,e.path_is_within(e.join_path(local,"build"),a.workspace_root))
        saved:=read_recent_projects(local)
        testing.expect(t,len(saved)==1 && !saved[0].explore_only,"The automatic layout location is resolved again on reopen")
        testing.expect(t,!generate_project(a,true))
        start_compiler(a,.Build,true)
        testing.expect(t,a.process_job==nil)
        testing.expect(t,save_editor(a,include_workspace=false)=="")

        for root in ([]string{example,demo}) {
            output:=e.join_path(root,"new.odin")
            testing.expect(t,!os.exists(output) && !os.exists(e.metadata_dir(root)))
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

    expect_cli_catalog :: proc(t:^testing.T,local,folder,source,marker:string) {
        catalog,err:=inspect_project_catalog(local,folder)
        if testing.expect(t,err=="",err) { expect_source_marker(t,&catalog,source,marker) }
    }

    @test
    project_picker_and_startup_index_the_selected_source :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        fixture:=e.join_path(odviser_home(),"build","startup-project-tests",fmt.aprintf("siblings-%d-%d",os.get_pid(),time.now()._nsec))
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
        a:=new(Editor); a.local_root=local; a.root=local
        mem.dynamic_arena_init(&a.view_arena); defer mem.dynamic_arena_destroy(&a.view_arena)
        mem.dynamic_arena_init(&a.generated_arena); defer mem.dynamic_arena_destroy(&a.generated_arena)
        defer release_document_arena(a)
        defer { e.destroy_job(a.index_job); e.destroy_syntax_store(&a.syntax_store); delete(a.status_owned,runtime.heap_allocator()) }
        if !testing.expect(t,prepare_editor_project(a)=="" && a.explore_only && same_path(a.workspace_root,local)) { return }
        if !testing.expect(t,open_project_directory(a,game),a.status) { return }
        expect_selected_catalog(t,a,game,"Game_Marker")
        testing.expect(t,a.explore_only && same_path(a.workspace_root,game))
        if !testing.expect(t,open_project_directory(a,translator),a.status) { return }
        expect_selected_catalog(t,a,translator,"Translator_Marker")
        expect_cli_catalog(t,local,translator,translator,"Translator_Marker")
        expect_cli_catalog(t,local,game,game,"Game_Marker")
        testing.expect(t,a.explore_only && same_path(a.workspace_root,translator))
        when !PROJECT_AUTHORING_ENABLED {
            testing.expect(t,!main_menu_enabled(a,.ProjectAccess))
            main_menu_run(a,.ProjectAccess)
            testing.expect(t,a.explore_only && read_project_access(translator).writable,"The disabled command preserves the project setting")
        }
        if !testing.expect(t,restore_startup_project(a) && prepare_editor_project(a)=="") { return }
        refresh_index(a); expect_selected_catalog(t,a,translator,"Translator_Marker")
        missing:=e.join_path(translator,"levels"); previous_job:=a.index_job
        testing.expect(t,!open_project_directory(a,missing) && strings.contains(a.status,missing))
        testing.expect(t,a.index_job==previous_job && same_path(a.index_job.catalog.root,translator))
        _,err:=inspect_project_catalog(local,missing); testing.expect(t,strings.contains(err,missing))
        testing.expect(t,!os.exists(e.project_path(game)) && !os.exists(missing))

        // A saved detached layout belongs to its selected source tree.
        workspace:=e.join_path(local,"build","detached-first-project")
        prior:=e.new_project(); prior.exploration_source=translator
        if !testing.expect(t,e.write_project_file(e.project_path(workspace),&prior)=="") { return }
        choice:=Startup_Project_Selection{2,translator,workspace,true}
        if !testing.expect(t,open_project_directory(a,choice.root,&choice),a.status) { return }
        expect_selected_catalog(t,a,translator,"Translator_Marker")
        testing.expect(t,same_path(a.workspace_root,workspace))
        expect_cli_catalog(t,local,workspace,translator,"Translator_Marker")
        testing.expect(t,!open_project_directory(a,game,&choice))
        stale:=Startup_Project_Selection{2,missing,workspace,true}
        testing.expect(t,!open_project_directory(a,missing,&stale) && same_path(a.index_job.catalog.root,translator))
    }

    @test
    exploration_switch_restores_legacy_files_in_each_source_project :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        fixture:=e.join_path(odviser_home(),"build","startup-project-tests",fmt.aprintf("metadata-%d-%d",os.get_pid(),time.now()._nsec))
        local:=e.join_path(fixture,"application")
        first:=e.join_path(fixture,"project-a")
        second:=e.join_path(fixture,"project-b")
        old:=e.join_path(local,"build","exploration","project-a-old","project-b-old")
        for dir in ([]string{first,second,old}) { if !testing.expect(t,os.make_directory_all(dir)==nil) { return } }
        legacy:=e.new_project(); e.annotation(&legacy,"main").notes="from the previous workspace"
        if !testing.expect(t,e.save_exploration_project(local,second,old,&legacy)=="") { return }
        report,_:=json.marshal(Exploration_Report{format_version=1,source_root=second,file_count=7})
        if !testing.expect(t,os.write_entire_file(e.join_path(old,"catalog.json"),report)==nil) { return }

        a:=new(Editor); a.local_root=local; a.root=first
        mem.dynamic_arena_init(&a.view_arena); defer mem.dynamic_arena_destroy(&a.view_arena)
        mem.dynamic_arena_init(&a.generated_arena); defer mem.dynamic_arena_destroy(&a.generated_arena)
        defer release_document_arena(a)
        defer { e.destroy_job(a.index_job) }
        defer delete(a.status_owned,runtime.heap_allocator())
        choice:=Startup_Project_Selection{1,second,old,true}
        append(&a.recent_projects,choice)
        if !testing.expect(t,prepare_editor_project(a)=="" && same_path(a.workspace_root,first)) { return }
        switched:=open_project_directory(a,second)
        if !testing.expect(t,switched && same_path(a.workspace_root,second),a.status) { return }
        testing.expect(t,e.annotation(&a.project,"main").notes=="from the previous workspace")
        catalog_path:=e.join_path(e.metadata_dir(second),"catalog.json")
        restored,read_err:=os.read_entire_file(catalog_path,context.allocator)
        testing.expect(t,read_err==nil && string(restored)==string(report))
        e.annotation(&a.project,"main").notes="newer note"
        a.catalog=&e.Catalog{root=second,file_count=11}
        main_menu_run(a,.Save)
        if !testing.expect(t,!a.save_catalog_pending && a.status=="Workspace and source catalog saved",a.status) { return }
        current,_:=os.read_entire_file(catalog_path,context.allocator); decoded:Exploration_Report
        testing.expect(t,json.unmarshal(current,&decoded)==nil && decoded.file_count==11 && same_path(decoded.workspace_root,second))

        {
            // Save during indexing keeps the existing catalog until the new one is ready.
            index_job:=a.index_job
            defer { a.index_job=index_job }
            indexing:e.Job
            a.index_job=&indexing
            a.catalog=nil
            e.annotation(&a.project,"main").notes="note saved while indexing"
            main_menu_run(a,.Save)
            if !testing.expect(t,a.save_catalog_pending && !a.dirty,a.status) { return }
            layout,layout_err:=e.load_project_file(e.exploration_project_path(second,second))
            testing.expect(t,layout_err=="" && e.annotation(&layout,"main").notes=="note saved while indexing")
            unchanged,_:=os.read_entire_file(catalog_path,context.allocator)
            testing.expect(t,string(unchanged)==string(current))
            a.catalog=&e.Catalog{root=second,file_count=12}
            service_pending_catalog_save(a)
            testing.expect(t,!a.save_catalog_pending && a.status=="Workspace and source catalog saved")
            current,_=os.read_entire_file(catalog_path,context.allocator)
            testing.expect(t,json.unmarshal(current,&decoded)==nil && decoded.file_count==12)
        }
        testing.expect(t,!os.exists(e.join_path(second,"catalog.json")) && !os.exists(e.metadata_dir(first)))
        if !testing.expect(t,open_project_directory(a,first) && open_project_directory(a,second,&choice)) { return }
        testing.expect(t,same_path(a.workspace_root,second) && e.annotation(&a.project,"main").notes=="note saved while indexing")
        reopened,_:=os.read_entire_file(catalog_path,context.allocator)
        testing.expect(t,string(reopened)==string(current),"Reopening a legacy recent does not replace newer metadata")
        b:=new(Editor); b.local_root=local
        testing.expect(t,restore_startup_project(b) && prepare_editor_project(b)=="" && same_path(b.workspace_root,second))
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
    startup_project_selection_requires_complete_absolute_paths :: proc(t:^testing.T) {
        local_path,workspace_path:="/project","/workspace"
        when ODIN_OS==.Windows { local_path="C:/project"; workspace_path="C:/workspace" }
        choice:=Startup_Project_Selection{format_version=1,root=local_path}
        testing.expect(t,startup_project_shape_valid(choice))
        choice.root="relative-project"; testing.expect(t,!startup_project_shape_valid(choice))
        choice.root=local_path; choice.explore_only=true
        testing.expect(t,!startup_project_shape_valid(choice))
        choice.workspace_root="relative-workspace"; testing.expect(t,!startup_project_shape_valid(choice))
        choice.workspace_root=workspace_path; testing.expect(t,startup_project_shape_valid(choice))
        choice.format_version=e.SOURCE_LOCATION_VERSION+1; testing.expect(t,!startup_project_shape_valid(choice))
    }

    @test
    startup_project_persistence_round_trip_and_automated_guards :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=odviser_home()
        fixture:=e.join_path(home,"build","startup-project-tests",fmt.aprintf("%d-%d",os.get_pid(),time.now()._nsec))
        // The simulated external source is outside the fixture's application
        // root, but every test artifact remains inside the real Odviser.
        if !testing.expect(t,e.validate_local_output(home,fixture)=="") { return }
        local:=e.join_path(fixture,"application")
        first,second:=e.join_path(local,"projects","first"),e.join_path(local,"projects","second")
        source:=e.join_path(fixture,"read-only-source")
        workspace:=e.join_path(local,"build","exploration")
        for path in ([]string{local,first,second,source,workspace}) {
            if !testing.expect(t,e.validate_local_output(home,path)=="") { return }
            if !testing.expect(t,os.make_directory_all(path)==nil) { return }
        }
        source_marker:=e.join_path(source,"source-marker.txt")
        if !testing.expect(t,os.write_entire_file(source_marker,"untouched source")==nil) { return }
        a,b:=new(Editor),new(Editor)
        a.local_root=local; b.local_root=local
        testing.expect(t,!restore_startup_project(b) && same_path(b.root,local),"Missing selection uses the local root when no demo exists")
        demo:=e.join_path(local,"examples","demo")
        if !testing.expect(t,os.make_directory_all(demo)==nil) { return }
        testing.expect(t,!restore_startup_project(b) && same_path(b.root,demo),"Missing selection prefers the included demo")

        // A previous release's last-project file seeds the new list.
        old:=Startup_Project_Selection{format_version=1,root=first}
        _=os.make_directory_all(filepath.dir(startup_project_path(local)))
        old_json,_:=json.marshal(old,{},allocator=context.temp_allocator)
        testing.expect(t,os.write_entire_file(startup_project_path(local),old_json)==nil && restore_startup_project(b) && same_path(b.root,first))
        a.root=first; a.workspace_root=first
        if !testing.expect(t,remember_startup_project(a)=="") { return }
        preference:=startup_project_path(local)
        testing.expect(t,os.exists(preference) && !os.exists(e.cat(preference,".tmp")),"A successful save renames the temporary file")
        testing.expect(t,restore_startup_project(b) && same_path(b.root,first) && !b.explore_only && b.workspace_root=="")
        original,read_error:=os.read_entire_file(preference,context.allocator)
        if !testing.expect(t,read_error==nil) { return }
        a.root=second; a.workspace_root=second
        a.smoke_frames=10; testing.expect(t,remember_startup_project(a)==""); a.smoke_frames=0
        a.profile.count=10; testing.expect(t,remember_startup_project(a)==""); a.profile.count=0
        a.explorer_smoke=true; testing.expect(t,remember_startup_project(a)==""); a.explorer_smoke=false
        after_automated,after_error:=os.read_entire_file(preference,context.allocator)
        testing.expect(t,after_error==nil && string(after_automated)==string(original),"Smoke and profile runs preserve the saved bytes")
        testing.expect(t,restore_startup_project(b) && same_path(b.root,first))

        if !testing.expect(t,remember_startup_project(a)=="") { return }
        testing.expect(t,restore_startup_project(b) && same_path(b.root,second),"Saving again replaces existing JSON on this platform")
        testing.expect(t,!os.exists(e.cat(preference,".tmp")))
        a.root=source; a.workspace_root=workspace; a.explore_only=true
        if !testing.expect(t,remember_startup_project(a)=="") { return }
        testing.expect(t,restore_startup_project(b) && b.explore_only && same_path(b.root,source) &&
            same_path(b.workspace_root,workspace),"Exploration restores an explicitly chosen detached workspace")
        data,_:=os.read_entire_file(preference,context.temp_allocator)
        recent:=decode_recent_projects(local,data)
        testing.expect(t,len(b.recent_projects)==3 && slice.equal(b.recent_projects[:],recent[:]),"A fresh launch restores the entire menu")
        if testing.expect(t,len(recent)==3) {
            testing.expect(t,recent[0].root==source && recent[0].workspace_root==workspace && recent[0].explore_only)
            testing.expect(t,recent[1].root==second && recent[2].root==first)
            recent=recent_with_first(recent,recent[2]); testing.expect(t,len(recent)==3 && recent[0].root==first)
            for i in 0..<RECENT_PROJECT_LIMIT+2 {
                recent=recent_with_first(recent,Startup_Project_Selection{format_version=1,root=e.join_path(local,fmt.aprintf("project-%d",i))})
            }
            testing.expect(t,len(recent)==RECENT_PROJECT_LIMIT && same_path(recent[len(recent)-1].root,e.join_path(local,"project-2")))
        }
        marker,marker_error:=os.read_entire_file(source_marker,context.allocator)
        testing.expect(t,marker_error==nil && string(marker)=="untouched source" && !os.exists(e.project_path(source)) &&
            !os.exists(e.join_path(source,"build")),"Remembering exploration never writes into its source tree")

        if !testing.expect(t,os.write_entire_file(preference,"invalid JSON")==nil) { return }
        testing.expect(t,!restore_startup_project(b) && prepare_editor_project(b)=="" && same_path(b.root,demo) && b.explore_only &&
            e.path_is_within(e.join_path(local,"build"),b.workspace_root),"Invalid saved JSON returns to the read-only demo")
    }
}
