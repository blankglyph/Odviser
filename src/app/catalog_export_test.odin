package main

import "core:encoding/json"
import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import e "../engine"

when ODIN_TEST {
    save_exploration_catalog :: proc(root:string,c:^e.Catalog) -> string {
        tmp,err:=stage_exploration_catalog(root,c)
        if err!="" { return err }
        defer os.remove(tmp)
        return publish_catalog_export(root,tmp)
    }

    // Check the JSON independently of the writer's types. Decoding back into
    // the same struct alone would miss renamed fields and accidental additions.
    catalog_fields :: proc(t:^testing.T,value:json.Value,names:[]string) -> json.Object {
        object,ok:=value.(json.Object)
        if !testing.expect(t,ok) { return nil }
        testing.expect_value(t,len(object),len(names))
        for name in names { testing.expectf(t,name in object,"Missing catalog field %s",name) }
        return object
    }

    @test
    catalog_export_v2_schema_and_external_sources :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t)
        root,library:=e.join_path(home,"sample"),e.join_path(home,"sample-library")
        for dir in ([]string{root,library}) { testing.expect(t,os.make_directory_all(dir)==nil) }
        file:=e.join_path(root,"main.odin")
        testing.expect(t,os.write_entire_file(file,"package sample\nhelper :: proc() {}\nrun :: proc() { helper() }\n")==nil)
        testing.expect(t,os.write_entire_file(e.join_path(library,"dep.odin"),"package dep\nexternal :: proc() {}\n")==nil)
        config:=e.new_project().config; append(&config.library_roots,library)
        catalog:=e.build_catalog(root,&config)
        append(&catalog.diagnostics,e.Diagnostic{message="fixture",source={file=file,line=2},warning=true})
        testing.expect_value(t,save_exploration_catalog(root,&catalog),"")
        data,read_err:=os.read_entire_file(catalog_save_path(root),context.allocator)
        value,parse_err:=json.parse(data,.JSON,parse_integers=true)
        if !testing.expect(t,read_err==nil && parse_err==nil) { return }
        top:=catalog_fields(t,value,{"format_version","source_root","analysis","file_count","declarations","relationships","diagnostics"})
        version,number:=top["format_version"].(json.Integer)
        owner,path:=top["source_root"].(json.String)
        count,integer:=top["file_count"].(json.Integer)
        testing.expect(t,"workspace_root" not_in top && number && version==2)
        testing.expect(t,path && string(owner)==e.canonical_path(root) && integer && count==2)
        declarations,ok:=top["declarations"].(json.Array)
        if !testing.expect(t,ok && len(declarations)>0) { return }
        decl:=catalog_fields(t,declarations[0],{"key","name","package_name","package_path","kind","signature","members",
                                             "documentation","restrictions","source","active","conditional","test_file","project_source"})
        catalog_fields(t,decl["source"],{"file","line","column","offset","end_offset"})
        edges,has_edges:=top["relationships"].(json.Array)
        diagnostics,has_diagnostics:=top["diagnostics"].(json.Array)
        if !testing.expect(t,has_edges && len(edges)==1 && has_diagnostics && len(diagnostics)==1) { return }
        edge:=catalog_fields(t,edges[0],{"from_key","to_key","label","kind","unresolved","conditional","source","nested_procedure"})
        nested,flag:=edge["nested_procedure"].(json.Boolean)
        testing.expect(t,flag && !bool(nested))
        kind,named:=edge["kind"].(json.String)
        testing.expect(t,named && kind=="Call")
        catalog_fields(t,diagnostics[0],{"graph","node","message","source","warning"})
        report:Exploration_Report
        if !testing.expect(t,json.unmarshal(data,&report,spec=.JSON,flags={.Disallow_Unknown_Fields})==nil) { return }
        local,external:=false,false
        for item in report.declarations {
            if item.name=="run" {
                local=item.project_source && item.package_path==catalog.root && item.source.file==e.canonical_path(file) &&
                      item.kind=="Procedure" && item.key==report.relationships[0].from_key
            }
            if item.name=="external" {
                external= !item.project_source && item.package_path==e.canonical_path(library) &&
                          item.source.file==e.canonical_path(e.join_path(library,"dep.odin"))
            }
        }
        testing.expect(t,local && external && report.relationships[0].to_key==e.cat(catalog.root,"::helper"))
        testing.expect(t,report.relationships[0].source.file==e.canonical_path(file) && report.diagnostics[0].source.file==e.canonical_path(file))
        testing.expect(t,catalog.diagnostics[0].source.file==file && !os.exists(e.project_path(root)) && !os.exists(e.project_cache_dir(root)))
        testing.expect(t,save_exploration_catalog(library,&catalog)!="" && !os.exists(catalog_save_path(library)))
    }

    @test
    catalog_export_after_move_uses_only_the_new_index :: proc(t:^testing.T) {
        arena:mem.Dynamic_Arena; mem.dynamic_arena_init(&arena); defer mem.dynamic_arena_destroy(&arena)
        context.allocator=mem.dynamic_arena_allocator(&arena)
        home:=test_project_path(t)
        old,moved:=e.join_path(home,"before-move"),e.join_path(home,"new location")
        testing.expect(t,os.make_directory_all(old)==nil)
        testing.expect(t,os.write_entire_file(e.join_path(old,"main.odin"),"package demo\nhelper :: proc() {}\nrun :: proc() { helper() }\n")==nil)
        first:=switch_test_open(t,home,old)
        index_cache_test_service(t,first); ensure_editor_tab(first)
        e.annotation(&first.project,e.cat(first.catalog.root,"::run")).notes="private note"
        save_workspace(first); await_catalog_export(t,first); switch_test_close(first)
        check_catalog_export(t,old,"run")
        if !testing.expect(t,os.rename(old,moved)==nil) { return }
        // A stale inspection report can travel with the project. Even a v1
        // report pointing at a live, different source must have no authority.
        testing.expect(t,os.make_directory_all(old)==nil)
        testing.expect(t,os.write_entire_file(e.join_path(old,"wrong.odin"),"package demo\nwrong :: 1\n")==nil)
        legacy:=e.cat(`{"format_version":1,"source_root":"`,e.canonical_path(old),`","workspace_root":"obsolete-workspace"}`)
        testing.expect(t,os.write_entire_file(catalog_save_path(moved),legacy)==nil)
        a:=switch_test_open(t,home,moved); defer switch_test_close(a)
        index_cache_test_service(t,a); ensure_editor_tab(a)
        key:=e.cat(e.canonical_path(moved),"::run")
        testing.expect(t,e.catalog_entry(a.catalog,key)!=nil && e.annotation(&a.project,key).notes=="private note")
        testing.expect_value(t,save_editor_on_leave(a),"")
        prior,_:=os.read_entire_file(catalog_save_path(moved),context.allocator)
        testing.expect(t,string(prior)==legacy)
        save_workspace(a)
        await_catalog_export(t,a)
        testing.expect(t,a.status=="Workspace and source catalog saved" && !os.exists(e.metadata_dir(old)))
        check_catalog_export(t,moved,"run")
        data,_:=os.read_entire_file(catalog_save_path(moved),context.allocator)
        for forbidden in ([]string{"before-move","obsolete-workspace","workspace_root","private note","wrong.odin"}) {
            testing.expectf(t,!strings.contains(string(data),forbidden),"Unexpected export text %s",forbidden)
        }
        report:Exploration_Report
        if !testing.expect(t,json.unmarshal(data,&report)==nil && len(report.relationships)==1) { return }
        edge:=report.relationships[0]
        testing.expect(t,edge.from_key==key && edge.to_key==e.cat(report.source_root,"::helper") &&
                         edge.source.file==e.canonical_path(e.join_path(moved,"main.odin")))
        for item in report.declarations { testing.expect(t,item.project_source && item.package_path==report.source_root) }
    }
}
