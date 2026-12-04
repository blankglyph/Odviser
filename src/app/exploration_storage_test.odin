package main

import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import e "../engine"

when ODIN_TEST {
    exploration_test_bytes :: proc(t:^testing.T,path:string) -> string {
        data,err:=os.read_entire_file(path,context.allocator)
        testing.expect(t,err==nil)
        return string(data)
    }

    @test
    exploration_current_primary_original_copy_and_move :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t)
        original,duplicate,moved:=e.join_path(home,"original"),e.join_path(home,"copy"),e.join_path(home,"renamed")
        for root in ([]string{original,duplicate}) {
            testing.expect(t,os.make_directory_all(root)==nil)
            testing.expect(t,os.write_entire_file(e.join_path(root,"main.odin"),"package demo\nrun :: proc() {}\n")==nil)
        }
        project:=e.new_project()
        project.workspace.left_width=417; append(&project.config.defines,"KEEP=1")
        catalog:=e.build_catalog(original,&project.config)
        entry:=e.catalog_entry(&catalog,e.cat(catalog.root,"::run"))
        if !testing.expect(t,entry!=nil) { return }
        note:=e.annotation(&project,entry.key); note.notes="review"; note.tags="todo"; note.favorite=true
        graph:=e.Graph{pan={37,81},zoom=.7}
        e.store_layout(&project,e.cat("relationships:v4:Call:",entry.key,":false:false:false:1"),&graph)
        testing.expect_value(t,e.save_exploration_project(original,&project),"")
        bytes:=transmute([]u8)exploration_test_bytes(t,e.project_path(original))
        testing.expect_value(t,e.write_metadata_file(e.project_path(duplicate),bytes),"")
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
            testing.expect(t,exploration_test_bytes(t,e.project_path(root))==string(bytes),"Open must not migrate files on disk")
            item.notes="copy edit" if root==duplicate else "original edit"
            testing.expect_value(t,save_editor(a,include_workspace=false),"")
            path:=e.exploration_project_path(root)
            disk,err:=e.load_project_file(path)
            testing.expect(t,err=="" && disk.exploration_source==".")
            testing.expect(t,e.annotation(&disk,key).notes==item.notes && !strings.contains(exploration_test_bytes(t,path),catalog.root))
            if root==duplicate {
                testing.expect(t,exploration_test_bytes(t,e.project_path(original))==string(bytes) && e.same_path(path,e.project_path(duplicate)))
            } else { testing.expect(t,e.same_path(path,e.project_path(original))) }
        }
        copy_project,err:=load_exploration_workspace(duplicate)
        testing.expect(t,err=="" && copy_project.annotations[0].notes=="copy edit")
        testing.expect_value(t,e.write_metadata_file(e.project_path(original),bytes),"")
        if !testing.expect(t,os.rename(original,moved)==nil) { return }
        after_move,msg:=load_exploration_workspace(moved)
        testing.expect(t,msg=="" && e.annotation(&after_move,e.cat(e.canonical_path(moved),"::run")).notes=="review")
        testing.expect_value(t,e.save_exploration_project(moved,&after_move),"")
        testing.expect(t,!os.exists(original) && exploration_test_bytes(t,e.project_path(moved))==string(bytes))
    }

    @test
    exploration_uses_current_sidecar_without_merging_reserved_primary :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        root:=test_project_path(t); sidecar:=e.join_path(e.metadata_dir(root),"layout.json")
        old:=e.new_project(); old.exploration_source=root
        e.annotation(&old,"legacy").notes="recover"
        current:=e.new_project(); current.exploration_source="."
        e.annotation(&current,"recent").tags="retain"
        testing.expect_value(t,e.write_project_file(e.project_path(root),&old),"")
        skipped,skip_err:=e.resolve_exploration(root)
        testing.expect(t,skip_err=="" && skipped.revision.reset && skipped.sidecar && len(skipped.project.annotations)==0)
        // The previous current-format writer included these extra fields.
        data,_:=strings.replace(string(e.snapshot(&current)),"{",`{"exploration_source_version":0,"exploration_primary_hash":"unused",`,1)
        testing.expect_value(t,e.write_metadata_file(sidecar,transmute([]u8)data),"")
        primary:=exploration_test_bytes(t,e.project_path(root))
        p,msg:=load_exploration_workspace(root)
        if !testing.expect_value(t,msg,"") { return }
        testing.expect(t,len(p.annotations)==1 && p.annotations[0].tags=="retain")
        testing.expect_value(t,e.save_exploration_project(root,&p),"")
        saved:=exploration_test_bytes(t,sidecar)
        testing.expect(t,!strings.contains(saved,"exploration_primary_hash") && !strings.contains(saved,"exploration_source_version"))
        testing.expect(t,exploration_test_bytes(t,e.project_path(root))==primary)
        again,err:=load_exploration_workspace(root)
        testing.expect(t,err=="" && len(again.annotations)==1 && again.annotations[0].tags=="retain")
    }

    @test
    exploration_rejects_ambiguous_or_invalid_metadata :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        for invalid,i in ([]string{
            `{"exploration_source":".","version":2,`, `{"version":2,"exploration_source":"."} trailing`,
            `{"version":999,"exploration_source":"."}`, `{"version":2,"exploration_source":"../elsewhere"}`,
            `{"version":2,"exploration_source":".","other_app":"unrelated"}`, `{"version":2,"exploration_source":"","exploration_source":"."}`,
            `{"version":2,"exploration_source":".","exploration_source_version":"bad"}`, `{}`,
        }) {
            for name in ([]string{"project.json","layout.json"}) {
                root:=test_project_path(t); path:=e.join_path(e.metadata_dir(root),name)
                testing.expect_value(t,e.write_metadata_file(path,transmute([]u8)invalid),"")
                _,msg:=load_exploration_workspace(root)
                testing.expectf(t,msg!="" && strings.contains(msg,name),"Unexpected load result %d %s: %s",i,name,msg)
                blank:=e.new_project()
                testing.expect(t,e.save_exploration_project(root,&blank)!="" && exploration_test_bytes(t,path)==invalid)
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
        {
            root:=test_project_path(t); sidecar:=e.join_path(e.metadata_dir(root),"layout.json")
            p:=e.new_project(); p.exploration_source="."; e.annotation(&p,"same").notes="primary"
            testing.expect_value(t,e.write_project_file(e.project_path(root),&p),"")
            p.exploration_source="."; e.annotation(&p,"same").notes="sidecar"
            testing.expect_value(t,e.write_project_file(sidecar,&p),"")
            before,other:=exploration_test_bytes(t,e.project_path(root)),exploration_test_bytes(t,sidecar)
            testing.expect(t,!open_project_directory(a,root) && a.root==active && strings.contains(a.status,"Conflicting"))
            testing.expect(t,e.save_exploration_project(root,&p)!="")
            testing.expect(t,before==exploration_test_bytes(t,e.project_path(root)) && other==exploration_test_bytes(t,sidecar))
        }
    }

    @test
    exploration_authored_primary_and_current_sidecar :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t); root:=persistence_fixture(t,home)
        authored:=e.new_project(); id:=e.create_graph(&authored,"demo",".","run")
        testing.expect_value(t,e.save_project(root,&authored),"")
        before:=exploration_test_bytes(t,e.project_path(root))
        sidecar:=e.join_path(e.metadata_dir(root),"layout.json")
        p:=e.new_project(); p.exploration_source="."; e.annotation(&p,"run").notes="saved layout"
        testing.expect_value(t,e.write_project_file(sidecar,&p),"")
        a:=switch_test_open(t,home,root); defer switch_test_close(a)
        g:=e.graph_by_id(&a.project,id)
        testing.expect(t,g!=nil && g.read_only && e.annotation(&a.project,"run").notes=="saved layout")
        testing.expect_value(t,save_editor(a,include_workspace=false),"")
        saved,msg:=load_exploration_workspace(root)
        testing.expect(t,msg=="" && saved.exploration_source=="." && e.annotation(&saved,"run").notes=="saved layout")
        testing.expect(t,before==exploration_test_bytes(t,e.project_path(root)))
        // A different document appearing after Open cannot be overwritten by Save.
        testing.expect_value(t,e.write_project_file(sidecar,&authored),"")
        other:=exploration_test_bytes(t,sidecar); a.dirty=true
        testing.expect(t,save_editor(a)!="" && a.dirty && exploration_test_bytes(t,sidecar)==other)
        _,msg=load_exploration_workspace(root)
        testing.expect(t,strings.contains(msg,"layout.json"))
        p.exploration_source="."; e.annotation(&p,"run").notes="other window"
        testing.expect_value(t,e.write_project_file(sidecar,&p),"")
        changed:=exploration_test_bytes(t,sidecar)
        testing.expect(t,strings.contains(save_editor(a),"changed on disk") && exploration_test_bytes(t,sidecar)==changed)
        testing.expect(t,!open_project_directory(a,root) && a.dirty)
        testing.expect(t,open_project_directory(a,root,proc(reason:string)->bool { return strings.contains(reason,"changed on disk") }))
        testing.expect(t,e.annotation(&a.project,"run").notes=="other window" && exploration_test_bytes(t,sidecar)==changed)
    }
}
