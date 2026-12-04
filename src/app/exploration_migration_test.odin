package main

import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import e "../engine"

when ODIN_TEST {
    migration_bytes :: proc(t:^testing.T,path:string) -> string {
        data,err:=os.read_entire_file(path,context.allocator)
        testing.expect(t,err==nil)
        return string(data)
    }

    @test
    exploration_legacy_primary_original_copy_and_move :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t)
        original,duplicate,moved:=e.join_path(home,"original"),e.join_path(home,"copy"),e.join_path(home,"renamed")
        for root in ([]string{original,duplicate}) {
            testing.expect(t,os.make_directory_all(root)==nil)
            testing.expect(t,os.write_entire_file(e.join_path(root,"main.odin"),"package demo\nrun :: proc() {}\n")==nil)
        }
        legacy:=e.new_project(); legacy.exploration_source=original; legacy.exploration_source_version=3
        legacy.workspace.left_width=417; append(&legacy.config.defines,"KEEP=1")
        catalog:=e.build_catalog(original,&legacy.config)
        entry:=e.catalog_entry(&catalog,e.cat(catalog.root,"::run"))
        if !testing.expect(t,entry!=nil) { return }
        note:=e.annotation(&legacy,entry.key); note.notes="review"; note.tags="todo"; note.favorite=true
        graph:=e.Graph{pan={37,81},zoom=.7}
        e.store_layout(&legacy,e.cat("relationships:v4:Call:",entry.key,":false:false:false:1"),&graph)
        // A snapshot retains the historical absolute declaration keys.
        bytes:=e.snapshot(&legacy)
        for root in ([]string{original,duplicate}) { testing.expect_value(t,e.write_metadata_file(e.project_path(root),bytes),"") }
        for root in ([]string{duplicate,original}) {
            a:=switch_test_open(t,home,root); defer switch_test_close(a)
            index_cache_test_service(t,a)
            key:=e.cat(a.catalog.root,"::run")
            testing.expect(t,e.catalog_entry(a.catalog,key)!=nil)
            item:=e.annotation(&a.project,key)
            testing.expect(t,item.notes=="review" && item.favorite && item.tags=="todo" && a.left_width==417)
            testing.expect(t,a.project.config.defines[0]=="KEEP=1" && a.project.exploration_source==".")
            view:e.Graph
            testing.expect(t,e.apply_layout(&a.project,e.cat("relationships:v4:Call:",key,":false:false:false:1"),&view) && view.pan==graph.pan)
            testing.expect(t,migration_bytes(t,e.project_path(root))==string(bytes),"Open must not migrate files on disk")
            item.notes="copy edit" if root==duplicate else "original edit"
            testing.expect_value(t,save_editor(a,include_workspace=false),"")
            path:=e.exploration_project_path(root)
            disk,err:=e.load_project_file(path)
            testing.expect(t,err=="" && disk.exploration_source=="." && disk.exploration_source_version==0)
            testing.expect(t,e.annotation(&disk,key).notes==item.notes && !strings.contains(migration_bytes(t,path),catalog.root))
            if root==duplicate {
                testing.expect(t,migration_bytes(t,e.project_path(original))==string(bytes) && migration_bytes(t,e.project_path(root))==string(bytes))
            } else { testing.expect(t,e.same_path(path,e.project_path(original))) }
        }
        copy_project,err:=load_exploration_workspace(duplicate)
        testing.expect(t,err=="" && copy_project.annotations[0].notes=="copy edit")
        testing.expect_value(t,e.write_metadata_file(e.project_path(original),bytes),"")
        if !testing.expect(t,os.rename(original,moved)==nil) { return }
        after_move,msg:=load_exploration_workspace(moved)
        testing.expect(t,msg=="" && e.annotation(&after_move,e.cat(e.canonical_path(moved),"::run")).notes=="review")
        testing.expect_value(t,e.save_exploration_project(moved,&after_move),"")
        testing.expect(t,!os.exists(original) && migration_bytes(t,e.project_path(moved))==string(bytes))
    }

    @test
    exploration_legacy_primary_recovery_is_once_only :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        root:=test_project_path(t); sidecar:=e.join_path(e.metadata_dir(root),"layout.json")
        old:=e.new_project(); old.exploration_source=root
        e.annotation(&old,"legacy").notes="recover"
        current:=e.new_project(); current.exploration_source="."
        e.annotation(&current,"recent").tags="retain"
        testing.expect_value(t,e.write_project_file(e.project_path(root),&old),"")
        testing.expect_value(t,e.write_project_file(sidecar,&current),"")
        primary:=migration_bytes(t,e.project_path(root))
        p,msg:=load_exploration_workspace(root)
        if !testing.expect_value(t,msg,"") { return }
        testing.expect(t,e.annotation(&p,"legacy").notes=="recover" && e.annotation(&p,"recent").tags=="retain")
        e.annotation(&p,"legacy").notes=""
        testing.expect_value(t,e.save_exploration_project(root,&p),"")
        again,err:=load_exploration_workspace(root)
        testing.expect(t,err=="" && e.annotation(&again,"legacy").notes=="" && e.annotation(&again,"recent").tags=="retain")
        testing.expect(t,migration_bytes(t,e.project_path(root))==primary)
        e.annotation(&old,"legacy").notes="changed separately"
        testing.expect_value(t,e.write_project_file(e.project_path(root),&old),"")
        _,err=load_exploration_workspace(root)
        testing.expect(t,strings.contains(err,"Conflicting"))
    }

    @test
    exploration_rejects_ambiguous_or_invalid_metadata :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        for invalid,i in ([]string{
            `{"exploration_source":".","version":2,`, `{"version":2,"exploration_source":"."} trailing`,
            `{"version":999,"exploration_source":"."}`, `{"version":2,"exploration_source":"../elsewhere"}`,
            `{"version":2,"exploration_source":".","other_app":"unrelated"}`, `{"version":2,"exploration_source":"","exploration_source":"."}`,
            `{"version":2,"exploration_source":".","exploration_source_version":999}`, `{}`,
        }) {
            for name in ([]string{"project.json","layout.json"}) {
                root:=test_project_path(t); path:=e.join_path(e.metadata_dir(root),name)
                testing.expect_value(t,e.write_metadata_file(path,transmute([]u8)invalid),"")
                _,msg:=load_exploration_workspace(root)
                testing.expectf(t,msg!="" && strings.contains(msg,name),"Unexpected load result %d %s: %s",i,name,msg)
                blank:=e.new_project()
                testing.expect(t,e.save_exploration_project(root,&blank)!="" && migration_bytes(t,path)==invalid)
                other:="project.json" if name=="layout.json" else "layout.json"
                testing.expect(t,!os.exists(e.join_path(e.metadata_dir(root),other)))
            }
        }
    }

    @test
    exploration_conflicting_sidecars_preserve_both_files_and_active_editor :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); active:=persistence_fixture(t,home)
        a:=switch_test_open(t,home,active); defer switch_test_close(a)
        for owner in ([]string{".",active}) {
            root:=test_project_path(t); sidecar:=e.join_path(e.metadata_dir(root),"layout.json")
            p:=e.new_project(); p.exploration_source=owner; e.annotation(&p,"same").notes="primary"
            testing.expect_value(t,e.write_project_file(e.project_path(root),&p),"")
            p.exploration_source="."; e.annotation(&p,"same").notes="sidecar"
            testing.expect_value(t,e.write_project_file(sidecar,&p),"")
            before,other:=migration_bytes(t,e.project_path(root)),migration_bytes(t,sidecar)
            testing.expect(t,!open_project_directory(a,root) && a.root==active && strings.contains(a.status,"Conflicting"))
            testing.expect(t,e.save_exploration_project(root,&p)!="")
            testing.expect(t,before==migration_bytes(t,e.project_path(root)) && other==migration_bytes(t,sidecar))
        }
    }

    @test
    exploration_authored_primary_and_legacy_sidecar :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        authored:=e.new_project(); id:=e.create_graph(&authored,"demo",".","run")
        testing.expect_value(t,e.save_project(root,&authored),"")
        before:=migration_bytes(t,e.project_path(root))
        sidecar:=e.join_path(e.metadata_dir(root),"layout.json")
        p:=e.new_project(); p.exploration_source=root; e.annotation(&p,"run").notes="legacy layout"
        testing.expect_value(t,e.write_project_file(sidecar,&p),"")
        a:=switch_test_open(t,home,root); defer switch_test_close(a)
        g:=e.graph_by_id(&a.project,id)
        testing.expect(t,g!=nil && g.read_only && e.annotation(&a.project,"run").notes=="legacy layout")
        testing.expect_value(t,save_editor(a,include_workspace=false),"")
        saved,msg:=load_exploration_workspace(root)
        testing.expect(t,msg=="" && saved.exploration_source=="." && e.annotation(&saved,"run").notes=="legacy layout")
        testing.expect(t,before==migration_bytes(t,e.project_path(root)))
        // A different document appearing after Open cannot be overwritten by Save.
        testing.expect_value(t,e.write_project_file(sidecar,&authored),"")
        other:=migration_bytes(t,sidecar); a.dirty=true
        testing.expect(t,save_editor(a)!="" && a.dirty && migration_bytes(t,sidecar)==other)
        _,msg=load_exploration_workspace(root)
        testing.expect(t,strings.contains(msg,"layout.json"))
        p.exploration_source="."; e.annotation(&p,"run").notes="other window"
        testing.expect_value(t,e.write_project_file(sidecar,&p),"")
        changed:=migration_bytes(t,sidecar)
        testing.expect(t,strings.contains(save_editor(a),"changed on disk") && migration_bytes(t,sidecar)==changed)
        testing.expect(t,!open_project_directory(a,root) && a.dirty)
        testing.expect(t,open_project_directory(a,root,proc(reason:string)->bool { return strings.contains(reason,"changed on disk") }))
        testing.expect(t,e.annotation(&a.project,"run").notes=="other window" && migration_bytes(t,sidecar)==changed)
    }
}
